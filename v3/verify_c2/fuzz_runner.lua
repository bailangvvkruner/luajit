-- Independent C2 randomized Lua-subset differential runner for LuaJIT v3 XI.
--
-- Runs deterministic generated cases (v3/verify_c2/fuzz_gen.lua) across:
--   * oracle: fresh source with jit.off (bytecode interpreter)
--   * plain:  fresh source on the process default engine (JIT on under default,
--             interpreter under -joff), warmed for repeated calls
--   * xi:     xi.compile(f) XI interpreter wrapper
--   * xi.jit: xi.jit.compile(f) trace-bridge wrapper where eligible; clean
--             static rejections are counted SKIP/expected, never FAIL
--
-- Output is deterministic and identical between default JIT and -joff runs
-- when all invariants hold (CASE lines + one PASS summary line). Mode-specific
-- trace counts are written only to an optional --stats-out file.
--
-- Rules:
--   PASS: accepted paths match oracle exactly (success/failure, multi-return
--         values incl. nan/inf/-0/nil, exact error strings) and invariants hold
--   SKIP: explicit negative corpus expected to reject cleanly, or xi.jit
--         static rejection of an interpreter-only positive shape (counted)
--   FAIL: differential mismatch on an eligible path, unexpected rejection of
--         a known M5 trace shape, unexpected acceptance of a negative case,
--         stats/bytecode/dump/trace/patch invariant violation.
--
-- Synthetic harness mutation hook (for v3/verify_c2/mutation_check.sh only):
--   local HARNESS_FAULT_MARKER = false -- C2_MUTATION_ANCHOR

local unpack_fn = unpack or table.unpack
local bit = require("bit")
local jitmod = require("jit")
local ju = require("jit.util")
local xi = require("jit.xi")

local HARNESS_FAULT_MARKER = false -- C2_MUTATION_ANCHOR

local script_path = (arg and arg[0]) or "v3/verify_c2/fuzz_runner.lua"
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
local gen = dofile(script_dir .. "/fuzz_gen.lua")

local opts = {
  seed = 20261227,
  cases = 300,
  max_fail = 30,
  only = nil,
  stats_out = nil,
  fault = nil,
  list = false,
}
do
  local i = 1
  while arg and i <= #arg do
    local a = arg[i]
    if a == "--seed" then i = i + 1; opts.seed = tonumber(arg[i])
    elseif a == "--cases" then i = i + 1; opts.cases = tonumber(arg[i])
    elseif a == "--max-fail" then i = i + 1; opts.max_fail = tonumber(arg[i])
    elseif a == "--only" then i = i + 1; opts.only = arg[i]
    elseif a == "--stats-out" then i = i + 1; opts.stats_out = arg[i]
    elseif a == "--fault" then i = i + 1; opts.fault = arg[i]
    elseif a == "--list" then opts.list = true
    else error("unknown option: " .. tostring(a)) end
    i = i + 1
  end
end

local jit_on = jitmod.status()
local checks, failures, printed_fail = 0, 0, 0
local cases_total, pass_cases, skip_cases, fail_cases = 0, 0, 0, 0
local jit_accepted, jit_rejected = 0, 0
local xi_accepted, xi_rejected = 0, 0
local trace_cases, abort_cases, no_trace_cases = 0, 0, 0

local function short(s)
  s = tostring(s)
  if #s > 200 then return s:sub(1, 197) .. "..." end
  return s
end

local function check(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    if printed_fail < opts.max_fail then
      printed_fail = printed_fail + 1
      print("FAIL " .. tostring(label))
    end
  end
  return cond and true or false
end

local function hash_string(s)
  local h = 7
  for i = 1, #s do
    h = (h * 131 + string.byte(s, i)) % 2147483647
  end
  return string.format("%08x", h)
end

local function A(...)
  return { n = select("#", ...), ... }
end

local function repr(v)
  local tv = type(v)
  if tv == "number" then
    if v ~= v then return "num:nan" end
    if v == math.huge then return "num:inf" end
    if v == -math.huge then return "num:-inf" end
    if v == 0 and 1 / v < 0 then return "num:-0" end
    return string.format("num:%.17g", v)
  elseif tv == "string" then
    return "str:" .. string.format("%q", v)
  elseif tv == "nil" then
    return "nil"
  elseif tv == "boolean" then
    return "bool:" .. tostring(v)
  elseif tv == "table" then
    return "table"
  elseif tv == "function" then
    return "function"
  end
  return "type:" .. tv
end

local function capture(fn, args)
  args = args or A()
  local p = A(pcall(fn, unpack_fn(args, 1, args.n)))
  local parts = {}
  for i = 1, p.n do parts[i] = repr(p[i]) end
  return table.concat(parts, "|")
end

local function m2_snapshot()
  local s = xi.stats()
  return {
    compiled = s.compiled, rejected = s.rejected,
    fallbacks = s.fallbacks, executed = s.executed,
    xi_insns = s.xi_insns, reused = s.reused,
    midfallbacks = s.midfallbacks, deopts = s.deopts,
  }
end

local function m2_same(a, b)
  local keys = { "compiled", "rejected", "fallbacks", "executed",
                 "xi_insns", "reused", "midfallbacks", "deopts" }
  for _, k in ipairs(keys) do
    if a[k] ~= b[k] then return false, k .. ":" .. tostring(a[k]) .. "/" .. tostring(b[k]) end
  end
  return true
end

local function jit_snapshot()
  local s = xi.jit.stats()
  check(type(s) == "table", "xi.jit.stats table")
  for _, k in ipairs({ "compile_attempts", "compile_rejections",
                       "trace_built", "trace_aborts" }) do
    local v = s[k]
    check(type(v) == "number" and v >= 0 and v == math.floor(v),
          "xi.jit.stats " .. k)
  end
  return {
    compile_attempts = s.compile_attempts,
    compile_rejections = s.compile_rejections,
    trace_built = s.trace_built,
    trace_aborts = s.trace_aborts,
  }
end

local function dumps_snapshot_stats_off() end -- placeholder for nojit list

local function bc_snapshot(fn)
  local out = {}
  for pc = 0, 511 do
    local ins = ju.funcbc(fn, pc)
    if ins == nil then break end
    out[pc + 1] = ins
  end
  return out
end

local function bc_eq(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end

local function bc_diff(a, b)
  local changed = {}
  local n = math.max(#a, #b)
  for i = 1, n do
    if a[i] ~= b[i] then changed[#changed + 1] = i end
  end
  return changed
end

local function bc_op(ins)
  return ins and bit.band(ins, 0xff) or -1
end

local function dump_bytes(fn)
  return string.dump(fn)
end

local function load_fn(src)
  local chunk, err = loadstring(src)
  if not chunk then return nil, err end
  local ok, fn = pcall(chunk)
  if not ok then return nil, fn end
  if type(fn) ~= "function" then return nil, "chunk did not return a function" end
  return fn
end

local function load_pair(src)
  local chunk, err = loadstring(src)
  if not chunk then return nil, nil, err end
  local ok, a, b = pcall(chunk)
  if not ok then return nil, nil, a end
  if type(a) ~= "function" or type(b) ~= "function" then
    return nil, nil, "chunk did not return two functions"
  end
  return a, b
end

local function reset_hotcounts()
  if jit_on then
    jitmod.off()
    jitmod.on()
  end
end

local function trace_link_ok(tr)
  if type(tr) ~= "number" or tr <= 0 then return false end
  local ti = ju.traceinfo(tr)
  return type(ti) == "table" and ti.linktype == "loop" and ti.link == tr
end

local argsets_cache = {}
local function get_argsets(kind)
  if not argsets_cache[kind] then
    argsets_cache[kind] = gen.argsets(kind)
  end
  return argsets_cache[kind]
end

-- mutate first observed plain result in copied harness only
local fault_active = (opts.fault == "corrupt_plain") or HARNESS_FAULT_MARKER
local fault_done = false
local function maybe_fault(got)
  if fault_active and not fault_done then
    fault_done = true
    return got .. "|MUTATED"
  end
  return got
end

local function run_plain_fn(case, argsets, oracle)
  local id = case.id
  local plain, perr = load_fn(case.source)
  if not plain then
    check(false, id .. " plain load failed: " .. tostring(perr))
    return
  end
  reset_hotcounts()
  local base = argsets[1]()
  local warm_n = (case.expect_xi == "reject") and 24 or 120
  for _ = 1, warm_n do
    pcall(plain, unpack_fn(base, 1, base.n))
  end
  if fault_active and not fault_done then
    -- Ensure deterministic fault target for --only fixed_001_numeric_loop or
    -- any first processed case.
    local a = argsets[1]()
    local got = maybe_fault(capture(plain, a))
    local want = capture(oracle, a)
    check(got == want, id .. " plain[1] got=" .. short(got) .. " want=" .. short(want))
  end
  for vi = 1, #argsets do
    local args = argsets[vi]()
    local got = capture(plain, args)
    local want = capture(oracle, args)
    if fault_active and not fault_done then got = maybe_fault(got) end
    check(got == want, id .. " plain[" .. vi .. "] got=" .. short(got) ..
                        " want=" .. short(want))
  end
  if #argsets >= 1 then
    local args = argsets[#argsets]()
    local got = capture(plain, args)
    local want = capture(oracle, args)
    if fault_active and not fault_done then got = maybe_fault(got) end
    check(got == want, id .. " plain repeat got=" .. short(got) ..
                        " want=" .. short(want))
  end
end

local function run_xi_fn(case, argsets, oracle)
  local id = case.id
  local f, ferr = load_fn(case.source)
  if not f then
    check(false, id .. " xi load failed: " .. tostring(ferr))
    return "fail"
  end
  local bc0 = bc_snapshot(f)
  local dump0 = dump_bytes(f)
  local s0 = m2_snapshot()
  local w, cerr = xi.compile(f)
  local s1 = m2_snapshot()
  local rejected = (w == nil)
  check(w ~= nil and type(w) == "function" and w ~= f or
        (case.expect_xi == "reject" and rejected),
        id .. " xi compile status (want=" .. case.expect_xi .. " err=" ..
        tostring(cerr) .. ")")
  check((case.expect_xi == "reject") == rejected,
        id .. " xi compile expectation mismatch")
  if rejected then
    check(type(cerr) == "string" and #cerr > 0, id .. " xi reject message")
    check(s1.rejected == s0.rejected + 1, id .. " xi rejected stats")
    check(s1.compiled == s0.compiled, id .. " xi rejected compiled unchanged")
    check(s1.fallbacks == s0.fallbacks and s1.executed == s0.executed and
          s1.xi_insns == s0.xi_insns and s1.midfallbacks == s0.midfallbacks and
          s1.deopts == s0.deopts, id .. " xi reject runtime stats unchanged")
    check(bc_eq(bc_snapshot(f), bc0), id .. " xi reject bytecode stable")
    check(dump_bytes(f) == dump0, id .. " xi reject dump stable")
    local a = argsets[1]()
    local got, want = capture(f, a), capture(oracle, a)
    check(got == want, id .. " xi reject original differential")
    if case.expect_xi == "reject" then
      xi_rejected = xi_rejected + 1
      return "skip"
    end
    return "fail"
  end
  -- accepted wrapper
  check(s1.compiled == s0.compiled + 1, id .. " xi compiled stats")
  check(s1.rejected == s0.rejected, id .. " xi accepted rejected unchanged")
  check(s1.reused == s0.reused, id .. " xi fresh compile not reused")
  check(s1.fallbacks == s0.fallbacks and s1.executed == s0.executed and
        s1.xi_insns == s0.xi_insns and s1.midfallbacks == s0.midfallbacks and
        s1.deopts == s0.deopts, id .. " xi compile runtime stats unchanged")
  check(bc_eq(bc_snapshot(f), bc0), id .. " xi compile bytecode stable")
  check(dump_bytes(f) == dump0, id .. " xi compile dump stable")
  local s_before = m2_snapshot()
  for vi = 1, #argsets do
    local args = argsets[vi]()
    local got, want = capture(w, args), capture(oracle, args)
    check(got == want, id .. " xi[" .. vi .. "] got=" .. short(got) ..
                        " want=" .. short(want))
  end
  local n = #argsets
  local last = (n >= 2) and n - 1 or 1
  for vi = n, last, -1 do
    local args = argsets[vi]()
    local got, want = capture(w, args), capture(oracle, args)
    check(got == want, id .. " xi repeat[" .. vi .. "] got=" .. short(got) ..
                        " want=" .. short(want))
  end
  local s2 = m2_snapshot()
  check(s2.fallbacks >= s2.midfallbacks, id .. " xi fallback/midfallback sanity")
  check(s2.deopts == s2.midfallbacks, id .. " xi deopt/midfallback sanity")
  check(s2.executed > s_before.executed, id .. " xi executed increment")
  check(s2.xi_insns >= s_before.xi_insns, id .. " xi_insns monotonic")
  check(dump_bytes(f) == dump0, id .. " xi dump stable after calls")
  xi_accepted = xi_accepted + 1
  return "accept"
end

local function run_jit_fn(case, argsets, oracle)
  local id = case.id
  local jf, jerr_load = load_fn(case.source)
  if not jf then
    check(false, id .. " jit load failed: " .. tostring(jerr_load))
    return "fail"
  end
  local bc0 = bc_snapshot(jf)
  local dump0 = dump_bytes(jf)
  local m20 = m2_snapshot()
  local js0 = jit_snapshot()
  local ju0 = ju.stats().compiled
  local jw, jerr = xi.jit.compile(jf)
  local js1 = jit_snapshot()
  check(js1.compile_attempts == js0.compile_attempts + 1, id .. " jit compile attempts")
  if jw == nil then
    local expect_reject = (case.expect_jit == "reject")
    local reject_ok = type(jerr) == "string" and #jerr > 0
    check(reject_ok, id .. " jit reject message")
    check(js1.compile_rejections == js0.compile_rejections + 1,
          id .. " jit compile rejection counted")
    local m2ok, m2why = m2_same(m2_snapshot(), m20)
    check(m2ok, id .. " jit reject leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
    check(bc_eq(bc_snapshot(jf), bc0), id .. " jit reject bytecode stable")
    check(dump_bytes(jf) == dump0, id .. " jit reject dump stable")
    check(not expect_reject or jw == nil, id .. " jit reject expectation")
    if case.expect_jit == "trace" or case.expect_jit == "trace_clean" then
      check(false, id .. " jit expected trace shape rejected: " .. tostring(jerr))
    end
    if not expect_reject then jit_rejected = jit_rejected + 1 end
    local a = argsets[1]()
    local got, want = capture(jf, a), capture(oracle, a)
    check(got == want, id .. " jit reject original differential got=" ..
                        short(got) .. " want=" .. short(want))
    return "rejected"
  end
  -- accepted wrapper
  check(jerr == nil, id .. " jit accept has no error")
  check(js1.compile_rejections == js0.compile_rejections,
        id .. " jit accept rejections unchanged")
  local m2c_ok, m2c_why = m2_same(m2_snapshot(), m20)
  check(m2c_ok, id .. " jit compile leaves M2 stats untouched" ..
                 (m2c_why and (" (" .. m2c_why .. ")") or ""))
  check(bc_eq(bc_snapshot(jf), bc0), id .. " jit compile bytecode stable")
  check(dump_bytes(jf) == dump0, id .. " jit compile dump stable")
  if case.expect_jit == "reject" then
    check(false, id .. " jit negative case unexpectedly accepted")
  end
  jit_accepted = jit_accepted + 1
  local base = argsets[1]()
  reset_hotcounts()
  local warm_ok = true
  local calls = 0
  for _ = 1, 160 do
    local ok = pcall(jw, unpack_fn(base, 1, base.n))
    calls = calls + 1
    if not ok then warm_ok = false break end
  end
  if jit_on and warm_ok then
    local allow_clean = (case.expect_jit ~= "trace")
    local extra = 0
    while extra < 2500 do
      if ju.funcinfo(jf).trace > 0 then break end
      if allow_clean and xi.jit.stats().trace_aborts > js0.trace_aborts then break end
      local ok = pcall(jw, unpack_fn(base, 1, base.n))
      calls = calls + 1
      extra = extra + 1
      if not ok then warm_ok = false break end
    end
  end
  check(warm_ok, id .. " jit warm result")
  check(calls >= 160, id .. " jit warm call count")
  local m2w_ok, m2w_why = m2_same(m2_snapshot(), m20)
  check(m2w_ok, id .. " jit warming leaves M2 stats untouched" ..
                 (m2w_why and (" (" .. m2w_why .. ")") or ""))
  check(dump_bytes(jf) == dump0, id .. " jit dump stable after warm")
  local tr = ju.funcinfo(jf).trace
  local js2 = jit_snapshot()
  local ju2 = ju.stats().compiled
  local built_delta = js2.trace_built - js0.trace_built
  local abort_delta = js2.trace_aborts - js0.trace_aborts
  local link_ok = trace_link_ok(tr)
  if jit_on then
    if case.expect_jit == "trace" then
      -- Fixed explicit closed shape: require one strict loop-linked root trace
      -- with no XI trace aborts.
      check(tr > 0, id .. " jit trace attached (trace=" .. tostring(tr) .. ")")
      check(link_ok, id .. " jit suffix root loop-linked")
      check(built_delta == 1 and abort_delta == 0,
            id .. " jit trace stats built=1 abort=0 got=" ..
            built_delta .. "/" .. abort_delta)
      check(ju2 == ju0 + 1, id .. " jit one root trace no side traces")
      if tr > 0 then trace_cases = trace_cases + 1 end
    else
      -- M5 contract: dynamic branch/PHI paths may either attach one verified
      -- root trace (aborted attempts before success are possible) or take the
      -- clean abort/penalty no-trace path. Differentials, bytecode patch,
      -- dump and stats truthfulness are still enforced below.
      local has_trace = tr > 0
      local clean_abort = (not has_trace) and built_delta == 0 and
                          abort_delta > 0
      check(has_trace or clean_abort, id .. " jit auto trace or clean abort")
      check((not has_trace) or link_ok, id .. " jit auto loop-linked if built")
      check((has_trace and built_delta == 1) or
            ((not has_trace) and built_delta == 0 and abort_delta > 0),
            id .. " jit auto stats truthful (got built/abort=" ..
            built_delta .. "/" .. abort_delta .. ")")
      check(ju2 == ju0 + (has_trace and 1 or 0),
            id .. " jit auto no side traces (compiled delta=" ..
            (ju2 - ju0) .. ")")
      if has_trace then trace_cases = trace_cases + 1
      elseif clean_abort then abort_cases = abort_cases + 1 end
    end
  else
    check(tr == 0, id .. " -joff jit no trace")
    check(not jit_on, id .. " -joff jit engine off")
    check(built_delta == 0 and abort_delta == 0, id .. " -joff jit no built/abort")
    check(ju2 == ju0, id .. " -joff jit no compiled traces")
    no_trace_cases = no_trace_cases + 1
  end
  local after = bc_snapshot(jf)
  local changed = bc_diff(bc0, after)
  local oldop = (#changed == 1) and bc_op(bc0[changed[1]]) or -1
  local newop = (#changed == 1) and bc_op(after[changed[1]]) or -1
  local patch_ok
  if jit_on and tr > 0 then
    patch_ok = (#changed == 1 and oldop == 85 and newop == 87)
  elseif jit_on then
    patch_ok = (#changed == 0) or (#changed == 1 and oldop == 85 and newop == 86)
  else
    patch_ok = (#changed == 0)
  end
  local len_ok = (#after == #bc0) and
                 (#after == 0 or after[#after] == bc0[#after])
  check(patch_ok, id .. " jit bytecode patch state changed=" .. #changed ..
                    " ops=" .. oldop .. "->" .. newop)
  check(len_ok, id .. " jit bytecode length/last preserved")
  for vi = 1, #argsets do
    local args = argsets[vi]()
    local got, want = capture(jw, args), capture(oracle, args)
    if fault_active and not fault_done then got = maybe_fault(got) end
    check(got == want, id .. " jit[" .. vi .. "] got=" .. short(got) ..
                        " want=" .. short(want))
  end
  local n = #argsets
  local last = (n >= 2) and n - 1 or 1
  for vi = n, last, -1 do
    local args = argsets[vi]()
    local got, want = capture(jw, args), capture(oracle, args)
    check(got == want, id .. " jit repeat[" .. vi .. "] got=" .. short(got) ..
                        " want=" .. short(want))
  end
  local js3 = jit_snapshot()
  local ju3 = ju.stats().compiled
  if case.expect_jit == "trace" then
    check(ju3 == ju2, id .. " jit variants no side traces")
    check(js3.trace_built == js2.trace_built,
          id .. " jit variants trace_built stable")
  else
    -- Dynamic M5 shapes may re-record a root trace (never an eligible side
    -- trace) after variant exits; require monotonic truthful stats and any
    -- attached final trace to remain loop-linked.
    check(ju3 >= ju2, id .. " jit variants compiled monotonic")
    check(js3.trace_built >= js2.trace_built,
          id .. " jit variants trace_built monotonic")
  end
  check(js3.trace_aborts >= js2.trace_aborts, id .. " jit variants aborts monotonic")
  local tr3 = ju.funcinfo(jf).trace
  check(tr3 == 0 or trace_link_ok(tr3), id .. " jit post-variant trace linked")
  check(dump_bytes(jf) == dump0, id .. " jit dump stable after variants")
  return "accepted"
end

-- Small mixed interpreter-only cases (upvalue/call) attempt xi.jit.compile
-- too; rejection is expected SKIP for auto families.
local function run_jit_simple_reject(case, jf, base_cmp)
  local id = case.id
  local bc0 = bc_snapshot(jf)
  local dump0 = dump_bytes(jf)
  local m20 = m2_snapshot()
  local js0 = jit_snapshot()
  local jw, jerr = xi.jit.compile(jf)
  local js1 = jit_snapshot()
  local rejected = (jw == nil)
  check(js1.compile_attempts == js0.compile_attempts + 1, id .. " jit simple attempts")
  check((rejected and type(jerr) == "string" and #jerr > 0) or
        ((not rejected) and jerr == nil), id .. " jit simple compile status")
  check(js1.compile_rejections == js0.compile_rejections + (rejected and 1 or 0),
        id .. " jit simple rejection count")
  local m2ok, m2why = m2_same(m2_snapshot(), m20)
  check(m2ok, id .. " jit simple leaves M2 stats untouched" ..
              (m2why and (" (" .. m2why .. ")") or ""))
  check(bc_eq(bc_snapshot(jf), bc0), id .. " jit simple bytecode stable")
  check(dump_bytes(jf) == dump0, id .. " jit simple dump stable")
  if case.expect_jit == "reject" then
    check(rejected, id .. " jit simple expected reject")
  end
  if rejected then
    jit_rejected = jit_rejected + 1
  else
    jit_accepted = jit_accepted + 1
  end
  check(base_cmp(jw or jf), id .. " jit simple base differential")
  return rejected and "rejected" or "accepted"
end

local UP_X = {
  function() return A(1) end,
  function() return A(2.5) end,
  function() return A(-0.0) end,
  function() return A(0 / 0) end,
  function() return A("2") end,
  function() return A("bad") end,
  function() return A(true) end,
  function() return A(nil) end,
}
local UP_V = {
  function() return A(20) end,
  function() return A(-3.5) end,
  function() return A("str") end,
  function() return A(false) end,
  function() return A(nil) end,
  function() return A(0 / 0) end,
  function() return A(math.huge) end,
  function() return A(true) end,
}

local function run_plain_upvalue(case)
  local id = case.id
  local get, set = load_pair(case.source)
  local oget, oset = load_pair(case.source)
  if not get or not oget then
    check(false, id .. " upvalue plain load failed")
    return
  end
  jitmod.off(oget)
  jitmod.off(oset)
  reset_hotcounts()
  local base = UP_X[1]()
  for _ = 1, 20 do pcall(get, unpack_fn(base, 1, base.n)) end
  for vi = 1, #UP_V do
    local vp = UP_V[vi]()
    set(unpack_fn(vp, 1, vp.n))
    oset(unpack_fn(vp, 1, vp.n))
    for xi_i = 1, #UP_X do
      local xp = UP_X[xi_i]()
      local got, want = capture(get, xp), capture(oget, xp)
      check(got == want, id .. " upvalue plain[" .. vi .. "," .. xi_i ..
                          "] got=" .. short(got) .. " want=" .. short(want))
    end
  end
end

local function run_xi_upvalue(case)
  local id = case.id
  local get, set = load_pair(case.source)
  local oget, oset = load_pair(case.source)
  if not get or not oget then
    check(false, id .. " upvalue xi load failed")
    return "fail"
  end
  jitmod.off(oget)
  jitmod.off(oset)
  local bc0 = bc_snapshot(get)
  local dump0 = dump_bytes(get)
  local s0 = m2_snapshot()
  local w, err = xi.compile(get)
  local s1 = m2_snapshot()
  check(w ~= nil and type(w) == "function" and w ~= get,
        id .. " upvalue xi compile accepted err=" .. tostring(err))
  if not w then return "fail" end
  check(s1.compiled == s0.compiled + 1, id .. " upvalue xi compiled stats")
  check(s1.rejected == s0.rejected, id .. " upvalue xi rejected unchanged")
  check(s1.reused == s0.reused, id .. " upvalue xi fresh not reused")
  check(s1.fallbacks == s0.fallbacks and s1.executed == s0.executed and
        s1.xi_insns == s0.xi_insns and s1.midfallbacks == s0.midfallbacks and
        s1.deopts == s0.deopts, id .. " upvalue xi compile stats untouched")
  check(bc_eq(bc_snapshot(get), bc0), id .. " upvalue xi bytecode stable")
  check(dump_bytes(get) == dump0, id .. " upvalue xi dump stable")
  local s_before = m2_snapshot()
  for vi = 1, #UP_V do
    local vp = UP_V[vi]()
    set(unpack_fn(vp, 1, vp.n))
    oset(unpack_fn(vp, 1, vp.n))
    for xi_i = 1, #UP_X do
      local xp = UP_X[xi_i]()
      local got, want = capture(w, xp), capture(oget, xp)
      check(got == want, id .. " upvalue xi[" .. vi .. "," .. xi_i ..
                          "] got=" .. short(got) .. " want=" .. short(want))
    end
    if vi == 4 then collectgarbage("collect") end
  end
  local s2 = m2_snapshot()
  check(s2.fallbacks >= s2.midfallbacks, id .. " upvalue fallback sanity")
  check(s2.deopts == s2.midfallbacks, id .. " upvalue deopt sanity")
  check(s2.executed > s_before.executed, id .. " upvalue executed increment")
  check(dump_bytes(get) == dump0, id .. " upvalue xi dump stable after calls")
  xi_accepted = xi_accepted + 1
  return "accept"
end

local function run_plain_call(case, argsets)
  local id = case.id
  local caller, callee = load_fn(case.source), load_fn(case.callee)
  local ocaller, ocallee = load_fn(case.source), load_fn(case.callee)
  if not caller or not callee or not ocaller or not ocallee then
    check(false, id .. " call plain load failed")
    return
  end
  jitmod.off(ocaller)
  jitmod.off(ocallee)
  reset_hotcounts()
  local base = argsets[1]()
  local bp = A(callee, unpack_fn(base, 1, base.n))
  for _ = 1, 120 do pcall(caller, unpack_fn(bp, 1, bp.n)) end
  for vi = 1, #argsets do
    local a = argsets[vi]()
    local ap, oap = A(callee, unpack_fn(a, 1, a.n)), A(ocallee, unpack_fn(a, 1, a.n))
    local got, want = capture(caller, ap), capture(ocaller, oap)
    check(got == want, id .. " call plain[" .. vi .. "] got=" .. short(got) ..
                        " want=" .. short(want))
  end
  local a = argsets[#argsets]()
  local ap, oap = A(callee, unpack_fn(a, 1, a.n)), A(ocallee, unpack_fn(a, 1, a.n))
  local got, want = capture(caller, ap), capture(ocaller, oap)
  check(got == want, id .. " call plain repeat got=" .. short(got) ..
                      " want=" .. short(want))
end

local function prepend_arg(fnarg, args)
  local out = { n = args.n + 1, fnarg }
  for i = 1, args.n do out[i + 1] = args[i] end
  return out
end

local function run_xi_call(case, argsets)
  local id = case.id
  local caller, callee = load_fn(case.source), load_fn(case.callee)
  local ocaller, ocallee = load_fn(case.source), load_fn(case.callee)
  if not caller or not callee or not ocaller or not ocallee then
    check(false, id .. " call xi load failed")
    return "fail"
  end
  jitmod.off(ocaller)
  jitmod.off(ocallee)
  local s0 = m2_snapshot()
  local cw, cerr = xi.compile(callee)
  local w, werr = xi.compile(caller)
  local s1 = m2_snapshot()
  check(cw ~= nil and type(cw) == "function" and w ~= nil and
        type(w) == "function", id .. " call xi compile accepted err=" ..
        tostring(cerr) .. "/" .. tostring(werr))
  if not cw or not w then return "fail" end
  check(s1.compiled == s0.compiled + 2, id .. " call xi compiled stats")
  check(s1.rejected == s0.rejected, id .. " call xi rejected unchanged")
  check(s1.reused == s0.reused, id .. " call xi fresh not reused")
  check(s1.fallbacks == s0.fallbacks and s1.executed == s0.executed and
        s1.xi_insns == s0.xi_insns and s1.midfallbacks == s0.midfallbacks and
        s1.deopts == s0.deopts, id .. " call xi compile stats untouched")
  local base = argsets[1]()
  local before_base = m2_snapshot()
  local base_ap = prepend_arg(cw, base)
  local base_got = capture(w, base_ap)
  local base_oap = prepend_arg(ocallee, argsets[1]())
  local base_want = capture(ocaller, base_oap)
  check(base_got == base_want, id .. " call xi base got=" .. short(base_got) ..
                               " want=" .. short(base_want))
  local after_base = m2_snapshot()
  check(after_base.fallbacks == before_base.fallbacks and
        after_base.midfallbacks == before_base.midfallbacks and
        after_base.deopts == before_base.deopts,
        id .. " call xi compiled-callee base no fallbacks")
  check(after_base.executed > before_base.executed,
        id .. " call xi compiled-callee executed")
  for vi = 1, #argsets do
    local a = argsets[vi]()
    local got = capture(w, prepend_arg(cw, a))
    local want = capture(ocaller, prepend_arg(ocallee, a))
    check(got == want, id .. " call xi[" .. vi .. "] got=" .. short(got) ..
                        " want=" .. short(want))
  end
  if true then
    local a = argsets[#argsets]()
    local got = capture(w, prepend_arg(cw, a))
    local want = capture(ocaller, prepend_arg(ocallee, a))
    check(got == want, id .. " call xi repeat got=" .. short(got) ..
                        " want=" .. short(want))
  end
  local s2 = m2_snapshot()
  check(s2.fallbacks >= s2.midfallbacks, id .. " call fallback sanity")
  check(s2.deopts == s2.midfallbacks, id .. " call deopt sanity")
  -- Strict nested-call fallback with non-wrapper side-effecting target must
  -- invoke target exactly once and preserve original caller semantics.
  local hits_w, hits_o = 0, 0
  local function target_w(x, a) hits_w = hits_w + 1; return x * 2 + a end
  local function target_o(x, a) hits_o = hits_o + 1; return x * 2 + a end
  jitmod.off(target_w)
  jitmod.off(target_o)
  local sb = m2_snapshot()
  local got = capture(w, prepend_arg(target_w, A(3, 4, 1)))
  local want = capture(ocaller, prepend_arg(target_o, A(3, 4, 1)))
  local sa = m2_snapshot()
  check(got == want, id .. " call xi nonwrapper fallback result")
  check(hits_w == 1, id .. " call xi nonwrapper target once (hits=" .. hits_w .. ")")
  check(hits_o == 1, id .. " call oracle nonwrapper target once")
  check(sa.fallbacks == sb.fallbacks + 1 and
        sa.midfallbacks == sb.midfallbacks + 1 and
        sa.deopts == sb.deopts + 1,
        id .. " call xi strict abort counts once")
  check(sa.executed == sb.executed, id .. " call xi aborted frame not executed")
  xi_accepted = xi_accepted + 1
  return "accept"
end

local function process_case(case)
  cases_total = cases_total + 1
  local id = case.id
  local fail_before = failures
  local status = "pass"
  if opts.list then
    print("CASELIST\t" .. id .. "\t" .. case.family .. "\t" .. case.kind ..
          "\t" .. case.expect_xi .. "\t" .. case.expect_jit .. "\t" ..
          hash_string(case.source))
    return
  end
  local argsets
  if case.kind == "upvalue" then
    argsets = { function() return A(1) end }
  else
    argsets = get_argsets(case.args_kind)
  end
  local digest_parts = {}
  if case.kind == "fn" then
    local oracle, oerr = load_fn(case.source)
    if not oracle then
      check(false, id .. " oracle load failed: " .. tostring(oerr))
      status = "fail"
    else
      jitmod.off(oracle)
      -- canonical oracle transcript used for CASE line
      for vi = 1, #argsets do
        local a = argsets[vi]()
        digest_parts[#digest_parts + 1] = capture(oracle, a)
      end
      run_plain_fn(case, argsets, oracle)
      local xstat = run_xi_fn(case, argsets, oracle)
      local jstat = run_jit_fn(case, argsets, oracle)
      if xstat == "skip" and jstat == "rejected" then
        status = "skip"
      elseif case.expect_jit == "auto" and xstat == "accept" and
             jstat == "rejected" then
        status = "skip"
      elseif xstat == "fail" or jstat == "fail" then
        status = "fail"
      end
    end
  elseif case.kind == "upvalue" then
    local oget, oset = load_pair(case.source)
    if not oget then
      check(false, id .. " upvalue oracle load failed")
      status = "fail"
    else
      jitmod.off(oget); jitmod.off(oset)
      local digest_oracle = oget
      local digest_oset = oset
      for vi = 1, #UP_V do
        local vp = UP_V[vi]()
        digest_oset(unpack_fn(vp, 1, vp.n))
        for xi_i = 1, #UP_X do
          local xp = UP_X[xi_i]()
          digest_parts[#digest_parts + 1] = capture(digest_oracle, xp)
        end
      end
      run_plain_upvalue(case)
      local xstat = run_xi_upvalue(case)
      local jf, _jset = load_pair(case.source)
      local oget2, oset2 = load_pair(case.source)
      if not jf or not oget2 then
        check(false, id .. " upvalue jit load failed")
        status = "fail"
      else
        jitmod.off(oget2); jitmod.off(oset2)
        local jstat = run_jit_simple_reject(case, jf, function(cand)
          local xp = UP_X[1]()
          return capture(cand, xp) == capture(oget2, xp)
        end)
        if jstat ~= "rejected" then
          status = "fail"
        elseif case.expect_jit == "auto" then
          status = "skip"
        end
      end
      if xstat == "fail" then status = "fail" end
    end
  elseif case.kind == "call" then
    local ocaller, ocallee = load_fn(case.source), load_fn(case.callee)
    if not ocaller or not ocallee then
      check(false, id .. " call oracle load failed")
      status = "fail"
    else
      jitmod.off(ocaller); jitmod.off(ocallee)
      for vi = 1, #argsets do
        local a = argsets[vi]()
        digest_parts[#digest_parts + 1] =
          capture(ocaller, prepend_arg(ocallee, a))
      end
      run_plain_call(case, argsets)
      local xstat = run_xi_call(case, argsets)
      local jcaller, jcallee = load_fn(case.source), load_fn(case.callee)
      local jo_caller, jo_callee = load_fn(case.source), load_fn(case.callee)
      if not jcaller or not jcallee or not jo_caller or not jo_callee then
        check(false, id .. " call jit load failed")
        status = "fail"
      else
        jitmod.off(jo_caller); jitmod.off(jo_callee)
        local jstat = run_jit_simple_reject(case, jcaller, function(cand)
          local a = argsets[1]()
          return capture(cand, prepend_arg(jcallee, a)) ==
                 capture(jo_caller, prepend_arg(jo_callee, a))
        end)
        if jstat ~= "rejected" then
          status = "fail"
        elseif case.expect_jit == "auto" then
          status = "skip"
        end
      end
      if xstat == "fail" then status = "fail" end
    end
  else
    check(false, id .. " unknown case kind: " .. tostring(case.kind))
    status = "fail"
  end
  local case_failed = (failures > fail_before)
  if case_failed then status = "fail" end
  if status == "fail" then
    fail_cases = fail_cases + 1
  elseif status == "skip" then
    skip_cases = skip_cases + 1
  else
    pass_cases = pass_cases + 1
  end
  if not opts.list then
    local digest = hash_string(table.concat(digest_parts, "\n"))
    print("CASE\t" .. id .. "\t" .. case.family .. "\t" .. status ..
          "\tvariants=" .. #argsets .. "\tsrc=" .. hash_string(case.source) ..
          "\tdigest=" .. digest)
    if (cases_total % 8) == 0 then collectgarbage("collect") end
  end
end

local function main()
  -- generate corpus with JIT disabled so generator code never creates traces
  local was_on = jitmod.status()
  if was_on then jitmod.off() end
  local cases, generated_count = gen.cases(opts.seed, opts.cases, true)
  if was_on then jitmod.on() end
  if opts.list then
    for _, c in ipairs(cases) do
      if not opts.only or c.id:find(opts.only, 1, true) then process_case(c) end
    end
    return 0
  end
  for _, c in ipairs(cases) do
    if not opts.only or c.id:find(opts.only, 1, true) then
      process_case(c)
    end
  end
  local fixed = #cases - generated_count
  print("PASS c2_fuzz seed=" .. tostring(opts.seed) ..
        " cases=" .. cases_total ..
        " generated=" .. generated_count ..
        " fixed=" .. fixed ..
        " checks=" .. checks ..
        " pass=" .. pass_cases ..
        " skip=" .. skip_cases ..
        " fail=" .. fail_cases ..
        " jit_accepted=" .. jit_accepted ..
        " jit_rejected=" .. jit_rejected ..
        " xi_accepted=" .. xi_accepted ..
        " xi_rejected=" .. xi_rejected)
  if opts.stats_out then
    local f, err = io.open(opts.stats_out, "w")
    if not f then error("cannot open stats-out: " .. tostring(err)) end
    f:write("mode=" .. (jit_on and "jit" or "joff") .. "\n")
    f:write("seed=" .. tostring(opts.seed) .. "\n")
    f:write("cases=" .. cases_total .. "\n")
    f:write("checks=" .. checks .. "\n")
    f:write("pass=" .. pass_cases .. "\n")
    f:write("skip=" .. skip_cases .. "\n")
    f:write("fail=" .. fail_cases .. "\n")
    f:write("failures=" .. failures .. "\n")
    f:write("jit_accepted=" .. jit_accepted .. "\n")
    f:write("jit_rejected=" .. jit_rejected .. "\n")
    f:write("jit_trace_cases=" .. trace_cases .. "\n")
    f:write("jit_abort_cases=" .. abort_cases .. "\n")
    f:write("jit_no_trace_cases=" .. no_trace_cases .. "\n")
    f:close()
  end
  if failures > 0 then return 1 end
  return 0
end

local harness_fns = {
  check, short, hash_string, A, repr, capture, m2_snapshot, m2_same,
  jit_snapshot, bc_snapshot, bc_eq, bc_diff, bc_op, dump_bytes, load_fn,
  load_pair, reset_hotcounts, trace_link_ok, get_argsets, maybe_fault,
  run_plain_fn, run_xi_fn, run_jit_fn, run_jit_simple_reject,
  run_plain_upvalue, run_xi_upvalue, run_plain_call, run_xi_call,
  prepend_arg, process_case, main,
}
for _, f in ipairs(harness_fns) do jitmod.off(f) end

local rc = main()
if rc ~= 0 then
  print("FAIL c2_fuzz checks=" .. checks .. " failures=" .. failures ..
        " fail_cases=" .. fail_cases)
end
os.exit(rc)
