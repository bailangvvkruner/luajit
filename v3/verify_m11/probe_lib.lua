-- Verifier-owned M11-S1 independent probe support library.
-- Pure Lua 5.1/LuaJIT-compatible; no candidate source imports. Structured
-- M11_* lines are parsed fail-closed by compare_lanes.py.
local M = {}
local MODULE_MAIN = debug.getinfo(1, "f").func

local function env_or(k, d)
  local ok, v = pcall(function() return os.getenv(k) end)
  if ok and v ~= nil and v ~= "" then return v end
  return d
end

M.getenv = function(k) return env_or(k, nil) end
M.lane = env_or("M11_LANE", "candidate_default")
M.control = env_or("M11_CONTROL", "")
M.is_oracle = M.lane == "oracle" or M.control == "oracle"
M.is_baseline = M.control == "baseline" or M.lane:match("^baseline_") ~= nil
M.is_joff = (not M.is_oracle) and (M.lane:match("_joff$") ~= nil or M.lane == "joff")
M.is_default = (not M.is_oracle) and not M.is_joff
M.checkhook = env_or("M11_CHECKHOOK_BUILT", "0") == "1" or
              env_or("M11_CHECKHOOK_COMPARE", "0") == "1"
M.checkhook_compare_only = env_or("M11_CHECKHOOK_COMPARE", "0") == "1"

local okj, jit_mod = pcall(require, "jit")
M.jit = okj and jit_mod or nil
local okju, ju_mod = pcall(require, "jit.util")
M.ju = okju and ju_mod or nil
local okx, xi_mod = pcall(require, "jit.xi")
M.xi = okx and xi_mod or nil
M.xi_present = M.xi ~= nil
M.xi_jit = (M.xi and type(M.xi.jit) == "table") and M.xi.jit or nil

-- Candidate API discovery is deliberately fail-closed: only explicit M11
-- opt-in entry APIs are candidates (never legacy xi.compile/xijit.compile or
-- xi.jit.compile_callframe). The exact frozen API name is recorded in the
-- proof after candidate report; unknown API surfaces fail every positive
-- criterion rather than silently falling back to bytecode or legacy wrappers.
local function pick_callable(mod, name, fn)
  if type(fn) == "function" then
    return { name = name, fn = fn }
  end
  return nil
end

local function discover_entry_api()
  if not M.xi then return nil end
  local xi = M.xi
  local cands = {}
  if type(xi.m11) == "table" then
    local sub = xi.m11
    local names = { "compile", "entry", "attach", "optin", "compile_entry",
                    "compile_whole", "compile_function" }
    for i = 1, #names do
      cands[#cands + 1] = { "xi.m11." .. names[i], sub[names[i]] }
    end
  end
  if type(xi.entry) == "table" then
    local sub = xi.entry
    local names = { "compile", "attach", "optin", "compile_entry",
                    "compile_whole", "enable" }
    for i = 1, #names do
      cands[#cands + 1] = { "xi.entry." .. names[i], sub[names[i]] }
    end
  end
  local top = { "compile_entry", "compile_whole", "compile_whole_function",
                "compile_m11", "m11_compile", "entry_compile", "entry",
                "attach", "optin", "enable_entry", "compile_function" }
  for i = 1, #top do
    cands[#cands + 1] = { "xi." .. top[i], xi[top[i]] }
  end
  if M.xi_jit then
    local jnames = { "compile_entry", "compile_whole", "compile_whole_function",
                     "m11_compile" }
    for i = 1, #jnames do
      cands[#cands + 1] = { "xi.jit." .. jnames[i], M.xi_jit[jnames[i]] }
    end
  end
  for i = 1, #cands do
    if type(cands[i][2]) == "function" then
      return { name = cands[i][1], fn = cands[i][2] }
    end
  end
  return nil
end

M.entry_api = nil
M.entry_api_name = "UNAVAILABLE"
if not M.is_oracle and not M.is_baseline then
  local api = discover_entry_api()
  if api then
    M.entry_api = api.fn
    M.entry_api_name = api.name
  end
end

M.can_jit = (not M.is_oracle) and (not M.is_joff) and (not M.is_baseline) and
            (M.jit ~= nil)
M.has_entry_api = M.entry_api ~= nil

-- Default-lane probes must keep global JIT enabled so the candidate entry and
-- any official-JIT post-deopt fallback are exercised, but verifier harness
-- loops/helpers must never be recorded by the official JIT. Otherwise a
-- harness loop trace contaminates vmstats and masquerades as M11 entry
-- recording. Mark only verifier module/probe functions JIT-off (recursively);
-- freshly loaded target chunks and their M11 entry remain JIT-enabled.
function M.disable_harness_jit(caller_main)
  if not M.jit or type(M.jit.off) ~= "function" then return end
  local seen = {}
  local function mark(f)
    if type(f) ~= "function" or seen[f] then return end
    seen[f] = true
    if not pcall(M.jit.off, f, true) then pcall(M.jit.off, f) end
  end
  if type(MODULE_MAIN) == "function" then mark(MODULE_MAIN) end
  for k, v in pairs(M) do
    if k ~= "entry_api" and type(v) == "function" then mark(v) end
  end
  if type(caller_main) == "function" then mark(caller_main) end
end

M.failures = 0
M.harness_errors = 0

local function safe_field(s)
  s = tostring(s)
  local out = {}
  for i = 1, #s do
    local b = s:byte(i)
    if b < 32 or b == 127 then
      out[#out + 1] = " "
    else
      out[#out + 1] = string.char(b)
    end
  end
  return table.concat(out)
end
M.safe = safe_field

local function allowed_byte(b)
  return (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or
         b == 46 or b == 95 or b == 58 or b == 45 or b == 44 or b == 47 or
         b == 61 or b == 43 or b == 42 or b == 40 or b == 41 or b == 35 or
         b == 39 or b == 34 or b == 91 or b == 93 or b == 123 or b == 125 or
         b == 59 or b == 33 or b == 63 or b == 60 or b == 62 or b == 64 or b == 38
end

function M.enc(s)
  s = tostring(s)
  local out = {}
  for i = 1, #s do
    local b = s:byte(i)
    if allowed_byte(b) then
      out[#out + 1] = string.char(b)
    else
      out[#out + 1] = string.format("%%%02X", b)
    end
  end
  return table.concat(out)
end

function M.norm_addr(s)
  s = tostring(s)
  return (s:gsub("0x[0-9a-fA-F]+", "0xHEX"))
end

function M.emit(kind, probe, ...)
  local parts = { kind, safe_field(probe) }
  for i = 1, select("#", ...) do
    parts[#parts + 1] = safe_field(select(i, ...))
  end
  io.write(table.concat(parts, "\t"), "\n")
  io.flush()
end

function M.info(probe, key, val)
  M.emit("M11_INFO", probe, key, val == nil and "nil" or tostring(val))
end

function M.sem(probe, name, value)
  M.emit("M11_SEM", probe, name, M.enc(value))
end

function M.hook(probe, name, key, value)
  M.emit("M11_HOOK", probe, name, key, M.enc(value))
end

function M.crit(probe, p, name, ok, reason)
  if ok then
    M.emit("M11_CRIT", probe, p, name, "PASS", reason or "ok")
  else
    M.failures = M.failures + 1
    M.emit("M11_CRIT", probe, p, name, "FAIL", reason or "failed")
  end
  return ok
end

function M.harness_error(probe, name, detail)
  M.harness_errors = M.harness_errors + 1
  io.stderr:write("M11_HARNESS_ERROR\t" .. safe_field(probe) .. "\t" ..
                  safe_field(name) .. "\t" .. safe_field(detail) .. "\n")
  io.stderr:flush()
  M.emit("M11_HARNESS_ERROR", probe, name, M.enc(detail))
end

function M.guard(probe, name, fn)
  local ok, err = xpcall(fn, function(e)
    return tostring(e) .. "\n" .. debug.traceback("", 1)
  end)
  if not ok then
    M.harness_error(probe, name, err)
  end
  return ok
end

function M.finish(probe)
  M.emit("M11_PROBE_DONE", probe, "failures=" .. tostring(M.failures),
         "harness_errors=" .. tostring(M.harness_errors), "lane=" .. M.lane)
  if M.harness_errors > 0 then os.exit(2) end
  if M.failures > 0 then os.exit(1) end
  os.exit(0)
end

function M.pack(...)
  return { n = select("#", ...), ... }
end

function M.unpackn(t, i, j)
  return unpack(t, i or 1, j or t.n)
end

local function stable(v, seen, depth)
  if seen == nil then seen = {} end
  if depth == nil then depth = 0 end
  local tv = type(v)
  if v == nil then return "nil" end
  if tv == "boolean" then return v and "true" or "false" end
  if tv == "number" then
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" end
    if v == -math.huge then return "-inf" end
    return tostring(v)
  end
  if tv == "string" then
    return string.format("%q", M.norm_addr(v))
  end
  if tv == "table" then
    if seen[v] then return "<rec>" end
    if depth > 8 then return "<deep>" end
    seen[v] = true
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
      local ta, tb = type(a), type(b)
      if ta ~= tb then return ta < tb end
      return tostring(a) < tostring(b)
    end)
    local parts = {}
    for i = 1, #keys do
      local k = keys[i]
      parts[#parts + 1] = stable(k, seen, depth + 1) .. "=" ..
                          stable(v[k], seen, depth + 1)
    end
    seen[v] = nil
    return "{" .. table.concat(parts, ";") .. "}"
  end
  return "<" .. tv .. ">"
end
M.stable = stable

function M.capture_multi(fn, ...)
  local args = M.pack(...)
  local ok, res = pcall(function()
    return M.pack(fn(M.unpackn(args)))
  end)
  if not ok then return "ERR:" .. M.norm_addr(res) end
  return "OK:" .. stable(res, {}, 0)
end

function M.error_capture(fn)
  local handler = function(msg)
    local tb = debug.traceback("", 1)
    return tostring(msg) .. "||" .. M.norm_addr(tb)
  end
  local ok, res = xpcall(fn, handler)
  if ok then
    return "OK:" .. stable(res, {}, 0)
  end
  return "ERR:" .. M.norm_addr(res)
end

function M.tb_counts(s)
  local tb = tostring(s):match("||(.*)$") or tostring(s)
  local frames, lua, c = 0, 0, 0
  for line in tb:gmatch("[^\n]+") do
    if line:match("^%s+") and not line:match("stack traceback:") then
      frames = frames + 1
      if line:match("^%s+%[C%]") then c = c + 1 else lua = lua + 1 end
    end
  end
  return "frames=" .. frames .. ",lua=" .. lua .. ",c=" .. c
end

function M.load_src(probe, label, src)
  local loader = loadstring or load
  local chunk, err = loader(src, "=" .. label)
  if not chunk then
    error("load_src failed probe=" .. tostring(probe) .. " label=" .. label ..
          " err=" .. tostring(err))
  end
  return chunk
end

function M.fresh(probe, label, src)
  local chunk = M.load_src(probe, label, src)
  local ok, a, b, c, d, e, f = pcall(chunk)
  if not ok then
    error("fresh chunk failed probe=" .. tostring(probe) .. " label=" .. label ..
          " err=" .. tostring(a))
  end
  return M.pack(a, b, c, d, e, f)
end

function M.copy_vals_with(vals, idx, val)
  local rv = {}
  for i = 1, (vals.n or #vals) do rv[i] = vals[i] end
  rv.n = vals.n or #vals
  rv[idx] = val
  return rv
end

-- M11 opt-in entry API adapter. Success requires identity (same Lua function,
-- no wrapper/C closure). Rejection is (false, nil, non-empty diagnostic).
function M.compile_entry(f)
  if M.is_oracle or M.is_baseline then
    return false, nil, "UNAVAILABLE:oracle"
  end
  if type(f) ~= "function" then
    return false, nil, "NON_FUNCTION_INPUT"
  end
  if not M.entry_api then
    return false, nil, "UNAVAILABLE:entry_api"
  end
  local ok, res, err = pcall(M.entry_api, f)
  if not ok then
    return false, nil, "THREW:" .. tostring(res)
  end
  if res == f then
    return true, f, "identity"
  end
  if type(res) == "function" then
    return false, nil, "NON_IDENTITY_RETURN"
  end
  if res == false or res == nil then
    local msg = tostring(err or "")
    if msg == "" then msg = (res == false) and "FALSE" or "NIL_ERROR" end
    return false, nil, msg
  end
  return false, nil, "UNEXPECTED_RETURN:" .. type(res)
end

function M.is_reject_error(err)
  if type(err) ~= "string" or err == "" then return false end
  if err == "NIL_ERROR" or err == "FALSE" or err:match("^THREW:") or
     err:match("^UNAVAILABLE:") or err == "NON_IDENTITY_RETURN" or
     err:match("^UNEXPECTED_RETURN:") then
    return false
  end
  return true
end

-- Candidate M11 stats adapter. Existing legacy M2 fields (compiled/rejected/
-- deopts/executed/...) are NOT interpreted as M11 entry counters. Only
-- explicit entry/m11/whole runtime counters are accepted; absence fails
-- closed in positive criteria. Mapping is pinned to the candidate report.
local function copy_num(src, dst, names)
  for i = 1, #names do
    local v = src and src[names[i]]
    if type(v) == "number" then dst[names[i]] = v end
  end
end

function M.raw_stats()
  local raw = {}
  if M.xi and type(M.xi.stats) == "function" then
    local ok, s = pcall(M.xi.stats)
    if ok and type(s) == "table" then
      for k, v in pairs(s) do
        if type(v) == "number" then raw["xi." .. tostring(k)] = v end
      end
      raw._xi = s
    end
  end
  local subs = {
    { "xi.m11", M.xi and type(M.xi.m11) == "table" and M.xi.m11 or nil },
    { "xi.entry", M.xi and type(M.xi.entry) == "table" and M.xi.entry or nil },
  }
  for i = 1, #subs do
    local pre, tab = subs[i][1], subs[i][2]
    if tab and type(tab.stats) == "function" then
      local ok, s = pcall(tab.stats)
      if ok and type(s) == "table" then
        for k, v in pairs(s) do
          if type(v) == "number" then raw[pre .. "." .. tostring(k)] = v end
        end
        raw["_" .. pre] = s
      end
    end
  end
  return raw
end

function M.entry_stats()
  local raw = M.raw_stats()
  local merged = {}
  local prefixes = { "xi.", "xi.m11.", "xi.entry." }
  for pi = 1, #prefixes do
    local pre = prefixes[pi]
    for k, v in pairs(raw) do
      if type(k) == "string" and k:sub(1, #pre) == pre and type(v) == "number" then
        local base = k:sub(#pre + 1)
        if merged[base] == nil then merged[base] = v end
      end
    end
  end
  local out = {
    raw = raw,
    merged = merged,
    available = false,
    compiled = 0, rejected = 0, executed = 0, deopts = 0,
    guard_failures = 0, replays = 0, declined = 0,
  }
  local function first(names)
    for i = 1, #names do
      local v = merged[names[i]]
      if type(v) == "number" then return v, true end
    end
    return 0, false
  end
  local any = false
  local v, got
  v, got = first({ "entry_compiled", "entry_attached", "m11_compiled",
                   "whole_compiled", "entry_accepted" })
  out.compiled = v; if got then any = true end
  v, got = first({ "entry_rejected", "entry_rejects", "m11_rejected",
                   "whole_rejected", "entry_declines", "entry_declined" })
  out.rejected = v; if got then any = true end
  v, got = first({ "entry_executed", "entry_calls", "entry_taken",
                   "entry_runs", "m11_executed", "whole_executed" })
  out.executed = v; if got then any = true end
  v, got = first({ "entry_deopts", "entry_deoptimizations", "entry_exits",
                   "m11_deopts", "whole_deopts", "entry_fallbacks" })
  out.deopts = v; if got then any = true end
  v, got = first({ "entry_guard_failures", "entry_guard_fails",
                   "entry_guards", "entry_guard_exits", "m11_guard_failures",
                   "whole_guard_failures" })
  out.guard_failures = v; if got then any = true end
  v, got = first({ "entry_replays", "entry_replay", "m11_replays",
                   "whole_replays" })
  out.replays = v; if got then any = true end
  v, got = first({ "entry_declined", "entry_declines", "entry_pre_effect_rejects" })
  out.declined = v; if got then any = true end
  out.available = any
  return out
end

function M.stats_delta(a, b)
  local r = {}
  for _, k in ipairs({ "compiled", "rejected", "executed", "deopts",
                       "guard_failures", "replays", "declined" }) do
    r[k] = (a[k] or 0) - (b[k] or 0)
  end
  return r
end

function M.fmt_entry(s)
  if not s then return "nil" end
  return table.concat({
    "avail=" .. tostring(s.available),
    "comp=" .. tostring(s.compiled or 0),
    "rej=" .. tostring(s.rejected or 0),
    "exec=" .. tostring(s.executed or 0),
    "deopt=" .. tostring(s.deopts or 0),
    "gfail=" .. tostring(s.guard_failures or 0),
    "replay=" .. tostring(s.replays or 0),
    "decl=" .. tostring(s.declined or 0),
  }, ",")
end

function M.raw_keys_string(raw)
  local keys = {}
  for k, v in pairs(raw or {}) do
    if type(k) == "string" and type(v) == "number" then
      keys[#keys + 1] = k
    end
  end
  table.sort(keys)
  return table.concat(keys, ",")
end

function M.statsreset()
  if M.xi then
    if type(M.xi.statsreset) == "function" then pcall(M.xi.statsreset) end
    if type(M.xi.m11) == "table" and type(M.xi.m11.statsreset) == "function" then
      pcall(M.xi.m11.statsreset)
    end
    if type(M.xi.entry) == "table" and type(M.xi.entry.statsreset) == "function" then
      pcall(M.xi.entry.statsreset)
    end
  end
  if M.ju and type(M.ju.statsreset) == "function" then pcall(M.ju.statsreset) end
end

function M.stats_m2()
  if not M.xi or type(M.xi.stats) ~= "function" then
    return { compiled = 0, rejected = 0, fallbacks = 0, midfallbacks = 0,
             deopts = 0, executed = 0, reused = 0, xi_insns = 0 }
  end
  local ok, s = pcall(M.xi.stats)
  if not ok or type(s) ~= "table" then
    return { compiled = 0, rejected = 0, fallbacks = 0, midfallbacks = 0,
             deopts = 0, executed = 0, reused = 0, xi_insns = 0 }
  end
  return {
    compiled = s.compiled or 0, rejected = s.rejected or 0,
    fallbacks = s.fallbacks or 0, midfallbacks = s.midfallbacks or 0,
    deopts = s.deopts or 0, executed = s.executed or 0,
    reused = s.reused or 0, xi_insns = s.xi_insns or 0,
  }
end

function M.stats_vm()
  local v = { trace_count = 0, ir = 0, mcode = 0, abort = 0, black = 0, penalty = 0 }
  if not M.ju or type(M.ju.vmstats) ~= "function" then return v end
  local ok, raw = pcall(M.ju.vmstats, { objects = false })
  if not ok or type(raw) ~= "table" then return v end
  local j = raw.jit or {}
  v.trace_count = j.trace_count or 0
  v.ir = j.ir_instructions or 0
  v.mcode = j.mcode_bytes or 0
  v.abort = j.abort_count or 0
  v.black = j.blacklist_count or 0
  v.penalty = j.penalty_active or 0
  return v
end

function M.delta(a, b)
  local r = {}
  for k, v in pairs(a) do r[k] = v - (b[k] or 0) end
  return r
end

function M.fmt_m2(d)
  return table.concat({ d.compiled or 0, d.rejected or 0, d.fallbacks or 0,
    d.midfallbacks or 0, d.deopts or 0, d.executed or 0, d.reused or 0,
    d.xi_insns or 0 }, "/")
end

function M.fmt_vm(d)
  return table.concat({ d.trace_count or 0, d.ir or 0, d.mcode or 0,
    d.abort or 0, d.black or 0, d.penalty or 0 }, "/")
end

function M.fmt_raw_stats(raw)
  local keys = {}
  for k, v in pairs(raw or {}) do
    if type(k) == "string" and type(v) == "number" then
      keys[#keys + 1] = k .. "=" .. tostring(v)
    end
  end
  table.sort(keys)
  return table.concat(keys, ",")
end

function M.reset()
  if M.jit then
    pcall(M.jit.off)
    if type(M.jit.flush) == "function" then pcall(M.jit.flush) end
  end
  M.statsreset()
  if type(collectgarbage) == "function" then
    pcall(collectgarbage, "collect")
    pcall(collectgarbage, "collect")
  end
  if M.can_jit and M.jit then pcall(M.jit.on) end
end

function M.trace_of(f)
  if not M.ju or type(M.ju.funcinfo) ~= "function" or type(f) ~= "function" then
    return 0
  end
  local ok, fi = pcall(M.ju.funcinfo, f)
  if not ok or type(fi) ~= "table" then return 0 end
  return fi.trace or 0
end

function M._call_runner(runner, vals)
  return runner(vals)
end

function M.record_compile(dmeta, f, okc, res, cerr)
  if type(dmeta) ~= "table" then return end
  dmeta.f = f
  dmeta.okc = okc
  dmeta.res = res
  dmeta.cerr = cerr
end

-- Shared two-pass runner. Pass 1 is a fresh JIT-off local bytecode oracle.
-- Pass 2 is a fresh chunk under the lane policy with optional prepare hook
-- (which attaches the M11 opt-in sidecar). Both runner invocations happen at
-- the exact same call site line so tracebacks are genuinely comparable.
function M.dual_run(probe, label, src, runner, prepare)
  local was_on = (M.can_jit and M.jit and M.jit.status()) and true or false
  local outs = {}
  local meta = { passes = 0 }
  for pass = 1, 2 do
    if M.jit then pcall(M.jit.off) end
    M.reset()
    if pass == 1 and M.jit then pcall(M.jit.off) end
    local vals = M.fresh(probe, label, src)
    local st0 = {
      entry = M.entry_stats(),
      m2 = M.stats_m2(),
      vm = M.stats_vm(),
    }
    local runvals = vals
    local prep = nil
    if pass == 2 and prepare then
      prep = prepare(vals, outs[1], meta)
      if prep ~= nil then runvals = prep end
    end
    local st1 = {
      entry = M.entry_stats(),
      m2 = M.stats_m2(),
      vm = M.stats_vm(),
    }
    outs[pass] = M._call_runner(runner, runvals)
    local st2 = {
      entry = M.entry_stats(),
      m2 = M.stats_m2(),
      vm = M.stats_vm(),
    }
    if pass == 2 then
      meta.passes = 2
      meta.vals2 = vals
      meta.runvals = runvals
      meta.prep = prep
      meta.st0 = st0; meta.st1 = st1; meta.st2 = st2
      meta.d_compile = {
        entry = M.stats_delta(st1.entry, st0.entry),
        m2 = M.delta(st1.m2, st0.m2),
        vm = M.delta(st1.vm, st0.vm),
      }
      meta.d_run = {
        entry = M.stats_delta(st2.entry, st1.entry),
        m2 = M.delta(st2.m2, st1.m2),
        vm = M.delta(st2.vm, st1.vm),
      }
      meta.d_total = {
        entry = M.stats_delta(st2.entry, st0.entry),
        m2 = M.delta(st2.m2, st0.m2),
        vm = M.delta(st2.vm, st0.vm),
      }
      meta.entry_run_snapshot = st2.entry
      meta.entry_compile_snapshot = st1.entry
      meta.tr_after = M.trace_of(runvals[1])
      meta.tr_orig = M.trace_of(vals[1])
    end
  end
  if M.jit then
    if was_on then pcall(M.jit.on) else pcall(M.jit.off) end
  end
  return outs[1], outs[2], meta, meta.vals2
end

function M.local_oracle(probe, label, src, runner, args_transform)
  local was_on = M.can_jit and M.jit and M.jit.status()
  if M.jit then pcall(M.jit.off) end
  local ok, res = pcall(function()
    M.reset()
    if M.can_jit and M.jit then pcall(M.jit.off) end
    local vals = M.fresh(probe, label, src)
    if args_transform then vals = args_transform(vals) end
    return runner(vals)
  end)
  if was_on and M.can_jit and M.jit then pcall(M.jit.on) end
  if not ok then error(res, 0) end
  return res
end

function M.header(probe)
  M.emit("M11_INFO", probe, "lane", M.lane)
  M.emit("M11_INFO", probe, "can_jit", tostring(M.can_jit))
  M.emit("M11_INFO", probe, "xi_present", tostring(M.xi_present))
  M.emit("M11_INFO", probe, "entry_api", tostring(M.entry_api_name))
  local st = M.entry_stats()
  M.emit("M11_INFO", probe, "entry_stats_available", tostring(st.available))
  M.emit("M11_INFO", probe, "entry_stats_init", M.fmt_entry(st))
  M.emit("M11_INFO", probe, "raw_stats_keys", M.raw_keys_string(st.raw))
  if M.jit then
    M.emit("M11_INFO", probe, "jit_version", tostring(M.jit.version or "unknown"))
    M.emit("M11_INFO", probe, "jit_status", tostring(M.jit.status()))
  end
end

function M.exit(probe)
  M.finish(probe)
end

-- Helper to require positive entry API acceptance/identity and entry execution.
function M.crit_entry_compile(probe, phase, name, meta)
  local okc = meta.okc == true
  local ident = okc and meta.res == meta.f
  local stats_ok = false
  local avail = meta.d_compile and meta.d_compile.entry and
                meta.d_compile.entry.compiled ~= nil
  local entry_st = meta.entry_compile_snapshot or meta.entry_stats_snapshot
  if entry_st then
    stats_ok = entry_st.available == true and
               meta.d_compile.entry.compiled >= 1
  end
  local pass = okc and ident and stats_ok
  local reason
  if pass then
    reason = "entry_compile_identity_stats_ok"
  else
    reason = "okc=" .. tostring(okc) .. ";ident=" .. tostring(ident) ..
             ";stats_ok=" .. tostring(stats_ok) ..
             ";comp=" .. (meta.d_compile and
               M.fmt_entry(meta.d_compile.entry) or "nil") ..
             ";cerr=" .. tostring(meta.cerr)
  end
  return M.crit(probe, phase, name, pass, reason)
end

function M.crit_entry_run(probe, phase, name, meta, min_exec, expect_deopt)
  local st = meta.entry_run_snapshot
  local pass = true
  local reason = ""
  if not st or not st.available then
    pass = false
    reason = "entry_stats_unavailable;d_run=" .. M.fmt_entry(meta.d_run.entry)
  elseif (meta.d_run.entry.executed or 0) < (min_exec or 1) then
    pass = false
    reason = "entry_executed_too_low;d_run=" .. M.fmt_entry(meta.d_run.entry)
  elseif (meta.d_run.entry.replays or 0) ~= 0 then
    pass = false
    reason = "entry_replay_counter_nonzero;d_run=" .. M.fmt_entry(meta.d_run.entry)
  elseif expect_deopt and (meta.d_run.entry.deopts or 0) < 1 then
    pass = false
    reason = "entry_deopt_counter_missing;d_run=" .. M.fmt_entry(meta.d_run.entry)
  elseif (not expect_deopt) and (meta.d_run.entry.deopts or 0) ~= 0 then
    pass = false
    reason = "unexpected_entry_deopt;d_run=" .. M.fmt_entry(meta.d_run.entry)
  else
    reason = "entry_run_counters_exact;d_run=" .. M.fmt_entry(meta.d_run.entry)
  end
  return M.crit(probe, phase, name, pass, reason)
end

-- Mark the verifier support module itself JIT-off before any probe loads.
M.disable_harness_jit()

return M
