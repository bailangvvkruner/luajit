-- CP3 deterministic fuzz/differential runner for the current tree.
-- Output contract: deterministic CASE lines plus one summary line; this stdout
-- is byte-identical under default JIT and -joff. Mode-specific/trace counts
-- are written only to --stats-out. Covers accepted M6-M9 shapes and explicit
-- M2/JIT rejection coverage for slice eligibility and general call, alloc,
-- CAT and LEN shapes.
local jitmod = require("jit")
local ju = require("jit.util")
local xi = require("jit.xi")

local unpack_fn = unpack or table.unpack
local script_path = (arg and arg[0]) or "v3/verify_cp3/fuzz_runner.lua"
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
local gen = assert(dofile(script_dir .. "/fuzz_gen.lua"))

local M8_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local PROTO_ERR = "prototype has unsupported flags for M8 JIT"
local STALE = {
  "M3 JIT", "M4 JIT", "M5 JIT", "M6 JIT", "M7 JIT",
  "M3 branch/PHI", "M4 branch/PHI", "M5 branch/PHI",
  "M6 table-store", "M7 coercion/table-store",
}
local HARNESS_FAULT_MARKER = false -- CP3_FUZZ_MUTATION_ANCHOR

if debug.getinfo(1, "f").func then
  jitmod.off(debug.getinfo(1, "f").func)
end
local jit_on = jitmod.status()

local opts = {
  seed = 20261227, cases = 120, max_fail = 30, stats_out = nil, fault = nil,
}
local i = 1
while i <= (arg and #arg or 0) do
  local a = arg[i]
  local function need()
    i = i + 1
    assert(arg[i], "missing value for " .. tostring(a))
    return arg[i]
  end
  if a == "--seed" then opts.seed = tonumber(need())
  elseif a == "--cases" then opts.cases = tonumber(need())
  elseif a == "--stats-out" then opts.stats_out = need()
  elseif a == "--fault" then opts.fault = need()
  else
    print("FAIL cp3_fuzz unknown argument: " .. tostring(a))
    os.exit(2)
  end
  i = i + 1
end
if not opts.seed or opts.seed <= 0 or opts.cases == nil or opts.cases < 0 then
  print("FAIL cp3_fuzz invalid seed/cases")
  os.exit(2)
end
opts.seed = math.floor(opts.seed)
opts.cases = math.floor(opts.cases)
local fault_active = (opts.fault == "corrupt") or HARNESS_FAULT_MARKER

local checks, failures, pass = 0, 0, 0
local stats = {
  mode = jit_on and "jit" or "joff", seed = opts.seed,
  fixed = 0, generated = 0, cases = 0, checks = 0,
  pass = 0, fail = 0, accept = 0, reject_jit = 0, reject_m2 = 0,
  jit_accepted = 0, jit_rejected = 0, m2_accepted = 0, m2_rejected = 0,
}
local function verify(cond, cid, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    if failures <= opts.max_fail then
      print("FAIL " .. tostring(cid) .. " " .. tostring(label))
    end
  end
  return cond
end

local function norm_err(e)
  return (tostring(e):gsub("^[^:]*:%d+: ", ""))
end
local function is_stale(err)
  if type(err) ~= "string" then return false end
  for _, s in ipairs(STALE) do
    if err:find(s, 1, true) then return true end
  end
  return false
end
local function numfmt(v)
  if v ~= v then return "nan" end
  if v == math.huge then return "inf" end
  if v == -math.huge then return "-inf" end
  if v == 0 and 1 / v < 0 then return "-0" end
  return string.format("%.17g", v)
end
local function key_rank(k)
  local t = type(k)
  if t == "number" then return "1:" .. numfmt(k) end
  if t == "string" then return "2:" .. string.format("%q", k) end
  if t == "boolean" then return k and "3:1" or "3:0" end
  return "4:" .. tostring(k)
end
local function val_repr(v, seen)
  local t = type(v)
  if t == "number" then return numfmt(v) end
  if t == "string" then return string.format("%q", v) end
  if t == "nil" or t == "boolean" then return tostring(v) end
  if t == "function" then return "<function>" end
  if t ~= "table" then return "<" .. t .. ">" end
  if seen[v] then return "<cycle>" end
  seen[v] = true
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return key_rank(a) < key_rank(b) end)
  local parts = {}
  for j = 1, #keys do
    local k = keys[j]
    parts[#parts + 1] = key_rank(k) .. "=" .. val_repr(v[k], seen)
  end
  seen[v] = nil
  return "{" .. table.concat(parts, ",") .. "}"
end
local function pack(...) return { n = select("#", ...), ... } end
local function hex32(n)
  n = math.floor(n) % 4294967296
  return string.format("%08x", n)
end
local function src_checksum(s)
  local h = 0
  for j = 1, #s do
    h = (h * 131 + string.byte(s, j)) % 4294967296
  end
  return hex32(h)
end
local function capture_call(fn, args, inspect_idx, fault)
  local r = pack(pcall(fn, unpack_fn(args, 1, #args)))
  local out
  if not r[1] then
    out = "err:" .. norm_err(r[2])
  else
    local parts = { "ok" }
    for j = 2, r.n do parts[#parts + 1] = val_repr(r[j], {}) end
    out = table.concat(parts, "|")
  end
  if inspect_idx then
    out = out .. "|arg=" .. val_repr(args[inspect_idx], {})
  end
  if fault then out = out .. "|MUTATED" end
  return out
end

local function load_case_fn(case)
  if case.bench then
    local m = assert(loadfile("v3/bench/" .. case.bench .. ".lua"))()
    return m.fn, m.make_args, m.expected
  end
  local chunk = assert(loadstring(case.src, "=" .. case.id))
  local fn = chunk()
  return fn
end

local function run_oracle(case)
  local was_on = jitmod.status()
  jitmod.off()
  local fn, make_args, expected = load_case_fn(case)
  if type(fn) == "function" then jitmod.off(fn) end
  if type(make_args) == "function" then jitmod.off(make_args) end
  if type(expected) == "function" then jitmod.off(expected) end
  local outs = {}
  for vi, v in ipairs(case.variants) do
    local args
    if case.bench then
      local m_args = make_args(v)
      args = {}
      for j = 1, #m_args do args[j] = m_args[j] end
    else
      args = case.make_args(v)
    end
    outs[vi] = capture_call(fn, args, case.inspect_args and
                            (case.inspect_arg_index or 1) or nil, false)
  end
  if was_on then jitmod.on() end
  return outs
end

local function compare_wrapper(wrapper, case, oracle_outs, cid, tag)
  for vi, v in ipairs(case.variants) do
    local args = case.make_args(v)
    local got = capture_call(wrapper, args,
      case.inspect_args and (case.inspect_arg_index or 1) or nil, false)
    verify(got == oracle_outs[vi], cid,
      tag .. " variant=" .. tostring(v) .. " got=" .. got ..
      " want=" .. oracle_outs[vi])
  end
end

local function trace_link_ok(tr)
  if type(tr) ~= "number" or tr <= 0 then return false end
  local ti = ju.traceinfo(tr)
  return type(ti) == "table" and ti.linktype == "loop" and ti.link == tr
end

local function run_case(case)
  local cid = case.id
  local before_checks, before_fail = checks, failures
  local oracle_outs = run_oracle(case)
  local digest = 0
  for _, s in ipairs(oracle_outs) do
    for j = 1, #s do digest = (digest * 131 + string.byte(s, j)) % 4294967296 end
  end
  local checksum = src_checksum(case.bench and ("bench:" .. case.bench) or case.src)
  stats[case.expect] = (stats[case.expect] or 0) + 1

  if case.expect == "reject_m2" then
    local f = load_case_fn(case)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local okc, w, err = pcall(xi.compile, f)
    local rejected = okc and w == nil and type(err) == "string"
    stats.m2_rejected = stats.m2_rejected + (rejected and 1 or 0)
    stats.m2_accepted = stats.m2_accepted + (rejected and 0 or 1)
    verify(rejected, cid, "M2 compile expected reject got=" .. tostring(err))
    if rejected then
      verify(err:find(case.reject_substr, 1, true) ~= nil, cid,
        "M2 reject msg contains " .. tostring(case.reject_substr) ..
        " got=" .. tostring(err))
      verify(not is_stale(err), cid, "M2 reject not stale: " .. tostring(err))
    end
    if jit_on then
      local fj = load_case_fn(case)
      local js0 = xi.jit.stats()
      local okj, wj, jerr = pcall(xi.jit.compile, fj)
      local js1 = xi.jit.stats()
      local jrej = okj and wj == nil and type(jerr) == "string"
      stats.jit_rejected = stats.jit_rejected + (jrej and 1 or 0)
      stats.jit_accepted = stats.jit_accepted + (jrej and 0 or 1)
      verify(jrej, cid, "JIT compile expected reject got=" .. tostring(jerr))
      if jrej then
        verify(jerr:find(case.reject_substr, 1, true) ~= nil, cid,
          "JIT reject msg contains " .. tostring(case.reject_substr) ..
          " got=" .. tostring(jerr))
        verify(not is_stale(jerr), cid,
          "JIT reject not stale: " .. tostring(jerr))
      end
      verify((js1.compile_attempts or 0) == (js0.compile_attempts or 0) + 1,
        cid, "compile_attempts +1")
      verify((js1.compile_rejections or 0) ==
             (js0.compile_rejections or 0) + (jrej and 1 or 0),
        cid, "compile_rejections truthful")
    end
  else
    local fm = load_case_fn(case)
    local okm, wm, cerr = pcall(xi.compile, fm)
    local m2ok = okm and type(wm) == "function" and cerr == nil
    stats.m2_accepted = stats.m2_accepted + (m2ok and 1 or 0)
    stats.m2_rejected = stats.m2_rejected + (m2ok and 0 or 1)
    verify(m2ok, cid, "M2 compile expected accept err=" .. tostring(cerr))
    if m2ok then compare_wrapper(wm, case, oracle_outs, cid, "M2") end

    if jit_on then
      local fj = load_case_fn(case)
      local js0 = xi.jit.stats()
      local okj, wj, jerr = pcall(xi.jit.compile, fj)
      local js1 = xi.jit.stats()
      if case.expect == "accept" then
        local jok = okj and type(wj) == "function" and jerr == nil
        stats.jit_accepted = stats.jit_accepted + (jok and 1 or 0)
        stats.jit_rejected = stats.jit_rejected + (jok and 0 or 1)
        verify(jok, cid, "JIT compile expected accept err=" .. tostring(jerr))
        if jok then
          compare_wrapper(wj, case, oracle_outs, cid, "JIT")
          local warm_vi = #case.variants
          local warm_v = case.variants[warm_vi]
          local warm_want = oracle_outs[warm_vi]
          local calls = 0
          while calls < 512 and (ju.funcinfo(fj).trace or 0) == 0 do
            local args = case.make_args(warm_v)
            local got = capture_call(wj, args,
              case.inspect_args and (case.inspect_arg_index or 1) or nil, false)
            verify(got == warm_want, cid,
              "JIT warm variant=" .. tostring(warm_v) .. " got=" .. got ..
              " want=" .. warm_want)
            if got ~= warm_want then break end
            calls = calls + 1
          end
          local tr = ju.funcinfo(fj).trace or 0
          verify(trace_link_ok(tr), cid,
            "JIT accepted loop trace attached tr=" .. tostring(tr) ..
            " calls=" .. tostring(calls))
          local js2 = xi.jit.stats()
          verify((js2.trace_built or 0) > (js1.trace_built or 0), cid,
            "JIT accepted trace_built increased " .. tostring(js1.trace_built) ..
            "->" .. tostring(js2.trace_built))
          verify((js2.trace_aborts or 0) == (js1.trace_aborts or 0), cid,
            "JIT accepted trace_aborts unchanged " ..
            tostring(js1.trace_aborts) .. "->" .. tostring(js2.trace_aborts))
          compare_wrapper(wj, case, oracle_outs, cid, "JIT-posttrace")
        end
        verify((js1.compile_attempts or 0) == (js0.compile_attempts or 0) + 1,
          cid, "compile_attempts +1")
        verify((js1.compile_rejections or 0) == (js0.compile_rejections or 0),
          cid, "compile_rejections unchanged")
      else
        local jrej = okj and wj == nil and type(jerr) == "string"
        stats.jit_rejected = stats.jit_rejected + (jrej and 1 or 0)
        stats.jit_accepted = stats.jit_accepted + (jrej and 0 or 1)
        verify(jrej, cid, "JIT compile expected reject got=" .. tostring(jerr))
        if jrej then
          verify(jerr == M8_ERR or jerr == PROTO_ERR, cid,
            "JIT reject exact active eligibility msg got=" .. tostring(jerr))
          verify(not is_stale(jerr), cid, "JIT reject not stale")
        end
        verify((js1.compile_attempts or 0) == (js0.compile_attempts or 0) + 1,
          cid, "compile_attempts +1")
        verify((js1.compile_rejections or 0) ==
               (js0.compile_rejections or 0) + (jrej and 1 or 0),
          cid, "compile_rejections truthful")
        verify(type(js1.trace_built) == "number" and
               js1.trace_built == js0.trace_built,
          cid, "rejected JIT compile no trace built")
      end
    end
  end

  stats.cases = stats.cases + 1
  stats.checks = checks
  stats.pass = pass
  local ok_case = failures == before_fail
  if ok_case then pass = pass + 1 end
  stats.pass = pass
  stats.fail = failures
  if not ok_case then
    print("CASE\t" .. cid .. "\t" .. case.family .. "\tfail\texpect=" ..
          case.expect .. "\tsrc=" .. checksum .. "\tdigest=" .. hex32(digest) ..
          "\tvariants=" .. #case.variants)
  else
    print("CASE\t" .. cid .. "\t" .. case.family .. "\tpass\texpect=" ..
          case.expect .. "\tsrc=" .. checksum .. "\tdigest=" .. hex32(digest) ..
          "\tvariants=" .. #case.variants)
  end
  if fault_active then
    verify(false, cid, "HARNESS_FAULT_MARKER active")
  end
end

local cases, fixed, ngen = gen.generate(opts.seed, opts.cases)
stats.fixed, stats.generated = fixed, ngen
jitmod.off(run_case)
for _, c in ipairs(cases) do run_case(c) end
stats.checks, stats.pass, stats.fail = checks, pass, failures

if opts.stats_out then
  local fh, err = io.open(opts.stats_out, "w")
  if not fh then
    print("FAIL cp3_fuzz cannot open stats_out: " .. tostring(err))
    os.exit(2)
  end
  for _, k in ipairs({ "mode", "seed", "cases", "fixed", "generated",
                       "checks", "pass", "fail", "accept", "reject_jit",
                       "reject_m2", "jit_accepted", "jit_rejected",
                       "m2_accepted", "m2_rejected" }) do
    fh:write(k .. "=" .. tostring(stats[k]) .. "\n")
  end
  fh:close()
end

if failures == 0 then
  print(string.format(
    "PASS cp3_fuzz seed=%d cases=%d fixed=%d generated=%d pass=%d fail=0 accept=%d reject_jit=%d reject_m2=%d",
    opts.seed, #cases, fixed, ngen, pass, stats.accept,
    stats.reject_jit, stats.reject_m2))
  os.exit(0)
else
  print(string.format(
    "FAIL cp3_fuzz seed=%d cases=%d fixed=%d generated=%d pass=%d failures=%d",
    opts.seed, #cases, fixed, ngen, pass, failures))
  os.exit(1)
end
