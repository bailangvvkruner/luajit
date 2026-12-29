-- Verifier-owned M11-S2 independent probe support library.
-- Target surface is the explicit runtime-only xi.m11s2 namespace
-- (xi.m11s2.optin / stats / statsreset). Legacy xi.m11.* is observed only
-- through separate regression helpers and never used as a fallback.
-- Pure Lua 5.1/LuaJIT-compatible; structured M11S2_* records are parsed
-- fail-closed by compare_lanes.py.
local M = {}
local MODULE_MAIN = debug.getinfo(1, "f").func
local PREFIX = "M11S2_"

local function env_or(k, d)
  local ok, v = pcall(function() return os.getenv(k) end)
  if ok and v ~= nil and v ~= "" then return v end
  return d
end

M.getenv = function(k) return env_or(k, nil) end
M.lane = env_or("M11S2_LANE", "candidate_default")
M.control = env_or("M11S2_CONTROL", "")
M.is_oracle = M.lane == "oracle" or M.control == "oracle"
M.is_baseline = M.control == "baseline" or M.lane:match("^baseline_") ~= nil

local okj, jit_mod = pcall(require, "jit")
M.jit = okj and jit_mod or nil
M.jit_initial_on = false
if M.jit and type(M.jit.status) == "function" then
  local ok, st = pcall(M.jit.status)
  M.jit_initial_on = ok and st == true
end
M.is_joff = (not M.is_oracle) and
            (M.lane:match("_joff$") ~= nil or M.lane == "joff" or
             not M.jit_initial_on)
M.is_default = (not M.is_oracle) and not M.is_joff

local okju, ju_mod = pcall(require, "jit.util")
M.ju = okju and ju_mod or nil
local okx, xi_mod = pcall(require, "jit.xi")
M.xi = okx and xi_mod or nil
M.xi_present = M.xi ~= nil
M.xi_jit = (M.xi and type(M.xi.jit) == "table") and M.xi.jit or nil
M.checkhook = env_or("M11S2_CHECKHOOK_BUILT", "0") == "1" or
              env_or("M11S2_CHECKHOOK_COMPARE", "0") == "1"
M.checkhook_compare_only = env_or("M11S2_CHECKHOOK_COMPARE", "0") == "1"

M.s2 = (M.xi and type(M.xi.m11s2) == "table") and M.xi.m11s2 or nil
M.legacy_m11 = (M.xi and type(M.xi.m11) == "table") and M.xi.m11 or nil

local function pick_api(tab, name)
  if type(tab) == "table" and type(tab[name]) == "function" then
    return tab[name]
  end
  return nil
end

M.entry_api = nil
M.entry_api_name = "UNAVAILABLE"
M.stats_fn = nil
M.stats_source = "UNAVAILABLE"
M.statsreset_fn = nil
M.legacy_api = nil
M.legacy_api_name = "UNAVAILABLE"
M.legacy_stats_fn = nil

function M._init_api()
  M.legacy_api = nil
  M.legacy_api_name = "UNAVAILABLE"
  M.legacy_stats_fn = nil
  if M.is_oracle then return end
  M.entry_api = pick_api(M.s2, "optin")
  if M.entry_api then
    M.entry_api_name = "xi.m11s2.optin"
    M.stats_fn = pick_api(M.s2, "stats")
    if M.stats_fn then M.stats_source = "xi.m11s2.stats" end
    M.statsreset_fn = pick_api(M.s2, "statsreset")
  end
  M.legacy_api = pick_api(M.legacy_m11, "optin")
  if M.legacy_api then M.legacy_api_name = "xi.m11.optin" end
  M.legacy_stats_fn = pick_api(M.legacy_m11, "stats")
end
M._init_api()

M.can_jit = (not M.is_oracle) and (not M.is_baseline) and (not M.is_joff) and
            (M.jit ~= nil)
M.has_entry_api = M.entry_api ~= nil

-- Mark verifier harness code JIT-off without touching freshly loaded target
-- chunks or disabling global JIT in the default lane.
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
    if type(v) == "function" then mark(v) end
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
  return (tostring(s):gsub("0x[0-9a-fA-F]+", "0xHEX"))
end

function M.emit(kind, probe, ...)
  local parts = { PREFIX .. kind, safe_field(probe) }
  for i = 1, select("#", ...) do
    parts[#parts + 1] = safe_field(select(i, ...))
  end
  io.write(table.concat(parts, "\t"), "\n")
  io.flush()
end

function M.info(probe, key, val)
  M.emit("INFO", probe, key, val == nil and "nil" or tostring(val))
end

function M.sem(probe, name, value)
  M.emit("SEM", probe, name, M.enc(value))
end

function M.hook(probe, name, key, value)
  M.emit("HOOK", probe, name, key, M.enc(value))
end

function M.crit(probe, p, name, ok, reason)
  if ok then
    M.emit("CRIT", probe, p, name, "PASS", reason or "ok")
  else
    M.failures = M.failures + 1
    M.emit("CRIT", probe, p, name, "FAIL", reason or "failed")
  end
  return ok
end

function M.harness_error(probe, name, detail)
  M.harness_errors = M.harness_errors + 1
  io.stderr:write("M11S2_HARNESS_ERROR\t" .. safe_field(probe) .. "\t" ..
                  safe_field(name) .. "\t" .. safe_field(detail) .. "\n")
  io.stderr:flush()
  M.emit("HARNESS_ERROR", probe, name, M.enc(detail))
end

function M.guard(probe, name, fn)
  local ok, err = xpcall(fn, function(e)
    return tostring(e) .. "\n" .. debug.traceback("", 1)
  end)
  if not ok then M.harness_error(probe, name, err) end
  return ok
end

function M.finish(probe)
  M.emit("PROBE_DONE", probe, "failures=" .. tostring(M.failures),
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
    if depth > 10 then return "<deep>" end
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

-- Explicit M11-S2 opt-in adapter: only xi.m11s2.optin is accepted; success
-- requires exact identity (same Lua function, never wrapper/C closure).
function M.compile_entry(f)
  if M.is_oracle or M.is_baseline then
    return false, nil, "UNAVAILABLE:oracle"
  end
  if type(f) ~= "function" then
    return false, nil, "NON_FUNCTION_INPUT"
  end
  if not M.entry_api then
    return false, nil, "UNAVAILABLE:xi_m11s2_optin"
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

local CANON = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
}
M.ENTRY_STAT_KEYS = CANON

local function read_numeric_stats(fn)
  local raw = {}
  if type(fn) ~= "function" then return raw, false end
  local ok, s = pcall(fn)
  if not ok or type(s) ~= "table" then return raw, false end
  for k, v in pairs(s) do
    if type(k) == "string" and type(v) == "number" then
      raw[k] = v
    end
  end
  return raw, true
end

function M.legacy_raw_stats()
  local raw, ok = read_numeric_stats(M.legacy_stats_fn)
  return raw, ok
end

function M.raw_stats()
  local raw, ok = read_numeric_stats(M.stats_fn)
  return raw, ok
end

function M.entry_stats()
  local raw, got = M.raw_stats()
  local out = {
    raw = raw,
    available = false,
    complete = false,
    gaps = {},
    compiled = 0, rejected = 0, executed = 0, deopts = 0,
    guard_failures = 0, replays = 0, declined = 0,
  }
  if not got then return out end
  local any = false
  for i = 1, #CANON do
    local k = CANON[i]
    local v = raw[k]
    if type(v) == "number" then
      any = true
      if k == "entry_compiled" then out.compiled = v
      elseif k == "entry_rejected" then out.rejected = v
      elseif k == "entry_executed" then out.executed = v
      elseif k == "entry_deopts" then out.deopts = v
      elseif k == "entry_guard_failures" then out.guard_failures = v
      elseif k == "entry_replays" then out.replays = v
      elseif k == "entry_declined" then out.declined = v end
    else
      out.gaps[#out.gaps + 1] = k
    end
  end
  out.available = any
  out.complete = (#out.gaps == 0)
  return out
end

function M.stats_delta(a, b)
  a = a or {}
  b = b or {}
  local r = {}
  local gaps = {}
  for _, k in ipairs({ "compiled", "rejected", "executed", "deopts",
                       "guard_failures", "replays", "declined" }) do
    if type(a[k]) == "number" and type(b[k]) == "number" then
      r[k] = a[k] - b[k]
    else
      r[k] = 0
      gaps[#gaps + 1] = "delta_" .. k
    end
  end
  r.available = (a.available == true) and (b.available == true)
  r.complete = (a.complete == true) and (b.complete == true) and (#gaps == 0)
  if not r.available then gaps[#gaps + 1] = "snapshot_unavailable" end
  if not (a.complete == true) then gaps[#gaps + 1] = "snapshot_a_incomplete" end
  if not (b.complete == true) then gaps[#gaps + 1] = "snapshot_b_incomplete" end
  r.gaps = gaps
  return r
end

function M.fmt_entry(s)
  if not s then return "nil" end
  return table.concat({
    "avail=" .. tostring(s.available),
    "complete=" .. tostring(s.complete),
    "comp=" .. tostring(s.compiled or 0),
    "rej=" .. tostring(s.rejected or 0),
    "exec=" .. tostring(s.executed or 0),
    "deopt=" .. tostring(s.deopts or 0),
    "gfail=" .. tostring(s.guard_failures or 0),
    "replay=" .. tostring(s.replays or 0),
    "decl=" .. tostring(s.declined or 0),
    "gaps=" .. table.concat(s.gaps or {}, "+"),
  }, ",")
end

function M.entry_fields(d)
  local parts = {}
  for _, k in ipairs({ "compiled", "rejected", "executed", "deopts",
                       "guard_failures", "replays", "declined" }) do
    parts[#parts + 1] = k .. "=" .. tostring((d and d[k]) or 0)
  end
  return table.concat(parts, ",")
end

function M.entry_zero_all(d)
  for _, k in ipairs({ "compiled", "rejected", "executed", "deopts",
                       "guard_failures", "replays", "declined" }) do
    if (d[k] or 0) ~= 0 then return false end
  end
  return true
end

function M.entry_exact(d, want)
  for _, k in ipairs({ "compiled", "rejected", "executed", "deopts",
                       "guard_failures", "replays", "declined" }) do
    if (d[k] or 0) ~= (want[k] or 0) then return false end
  end
  return true
end

function M.raw_keys_string(raw)
  local keys = {}
  for k, v in pairs(raw or {}) do
    if type(k) == "string" and type(v) == "number" then keys[#keys + 1] = k end
  end
  table.sort(keys)
  return table.concat(keys, ",")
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

function M.statsreset()
  if M.statsreset_fn then pcall(M.statsreset_fn) end
  if M.ju and type(M.ju.statsreset) == "function" then pcall(M.ju.statsreset) end
end

function M.stats_m2()
  if not M.xi or type(M.xi.stats) ~= "function" then return {} end
  local ok, s = pcall(M.xi.stats)
  if not ok or type(s) ~= "table" then return {} end
  return s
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

function M.fmt_vm(d)
  return table.concat({ d.trace_count or 0, d.ir or 0, d.mcode or 0,
    d.abort or 0, d.black or 0, d.penalty or 0 }, "/")
end

function M.reset()
  if M.jit then
    if type(M.jit.flush) == "function" then pcall(M.jit.flush) end
    if M.can_jit then
      pcall(M.jit.on)
    else
      pcall(M.jit.off)
    end
  end
  M.statsreset()
  if type(collectgarbage) == "function" then
    pcall(collectgarbage, "collect")
    pcall(collectgarbage, "collect")
  end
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

-- Shared two-pass runner: pass 1 is a fresh JIT-off local bytecode oracle;
-- pass 2 is a fresh chunk in the lane policy with optional prepare hook.
function M.dual_run(probe, label, src, runner, prepare)
  local was_on = (M.jit and type(M.jit.status) == "function" and
                  pcall(M.jit.status) and M.jit.status()) and true or false
  local outs = {}
  local meta = { passes = 0 }
  for pass = 1, 2 do
    M.reset()
    if pass == 1 and M.jit then pcall(M.jit.off) end
    local vals = M.fresh(probe, label, src)
    local st0 = {
      entry = M.entry_stats(),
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
      vm = M.stats_vm(),
    }
    outs[pass] = M._call_runner(runner, runvals)
    local st2 = {
      entry = M.entry_stats(),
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
        vm = M.delta(st1.vm, st0.vm),
      }
      meta.d_run = {
        entry = M.stats_delta(st2.entry, st1.entry),
        vm = M.delta(st2.vm, st1.vm),
      }
      meta.d_total = {
        entry = M.stats_delta(st2.entry, st0.entry),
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
  local was_on = (M.jit and type(M.jit.status) == "function" and
                  pcall(M.jit.status) and M.jit.status()) and true or false
  if M.jit then pcall(M.jit.off) end
  local ok, res = pcall(function()
    M.reset()
    if M.jit then pcall(M.jit.off) end
    local vals = M.fresh(probe, label, src)
    if args_transform then vals = args_transform(vals) end
    return runner(vals)
  end)
  if was_on and M.can_jit and M.jit then pcall(M.jit.on) end
  if not ok then error(res, 0) end
  return res
end

function M.header(probe)
  M.emit("INFO", probe, "lane", M.lane)
  M.emit("INFO", probe, "can_jit", tostring(M.can_jit))
  M.emit("INFO", probe, "is_joff", tostring(M.is_joff))
  M.emit("INFO", probe, "xi_present", tostring(M.xi_present))
  M.emit("INFO", probe, "entry_api", tostring(M.entry_api_name))
  M.emit("INFO", probe, "stats_source", tostring(M.stats_source))
  M.emit("INFO", probe, "legacy_api", tostring(M.legacy_api_name))
  if M.jit and type(M.jit.status) == "function" then
    local ok, st = pcall(M.jit.status)
    M.emit("INFO", probe, "jit_enabled",
      tostring(M.jit_initial_on and ok and st == true))
  else
    M.emit("INFO", probe, "jit_enabled", tostring(M.jit_initial_on))
  end
  local st = M.entry_stats()
  M.emit("INFO", probe, "entry_stats_available", tostring(st.available))
  M.emit("INFO", probe, "entry_stats_complete", tostring(st.complete))
  M.emit("INFO", probe, "entry_stats_init", M.fmt_entry(st))
  M.emit("INFO", probe, "raw_stats_keys", M.raw_keys_string(st.raw))
  if M.jit then
    M.emit("INFO", probe, "jit_version", tostring(M.jit.version or "unknown"))
  end
end

function M.exit(probe)
  M.finish(probe)
end

function M.crit_entry_compile(probe, phase, name, meta)
  local okc = meta.okc == true
  local ident = okc and meta.res == meta.f
  local d = meta.d_compile and meta.d_compile.entry or {}
  local avail = (meta.entry_compile_snapshot and
                 meta.entry_compile_snapshot.available == true and
                 meta.entry_compile_snapshot.complete == true)
  local comp_ok = avail and (d.compiled or 0) >= 1
  local no_rej = avail and (d.rejected or 0) == 0
  local no_exec = avail and (d.executed or 0) == 0 and (d.deopts or 0) == 0
  local replay0 = avail and (d.replays or 0) == 0
  local pass = okc and ident and comp_ok and no_rej and no_exec and replay0
  local reason
  if pass then
    reason = "entry_compile_identity_stats_ok"
  else
    reason = "okc=" .. tostring(okc) .. ";ident=" .. tostring(ident) ..
             ";avail=" .. tostring(avail) ..
             ";comp=" .. tostring(comp_ok) .. ";norej=" .. tostring(no_rej) ..
             ";noexec=" .. tostring(no_exec) .. ";replay0=" .. tostring(replay0) ..
             ";api=" .. tostring(M.entry_api_name) ..
             ";d_compile=" .. M.fmt_entry(d) ..
             ";cerr=" .. tostring(meta.cerr)
  end
  return M.crit(probe, phase, name, pass, reason)
end

function M.crit_entry_run(probe, phase, name, meta, min_exec, expect_deopt)
  local st = meta.entry_run_snapshot
  local d = meta.d_run and meta.d_run.entry or {}
  local pass = true
  local reason = ""
  if not st or not st.available or not st.complete then
    pass = false
    reason = "entry_stats_unavailable_or_incomplete;d_run=" .. M.fmt_entry(st)
  elseif (d.executed or 0) < (min_exec or 1) then
    pass = false
    reason = "entry_executed_too_low;d_run=" .. M.fmt_entry(d)
  elseif (d.replays or 0) ~= 0 then
    pass = false
    reason = "entry_replay_counter_nonzero;d_run=" .. M.fmt_entry(d)
  elseif (d.compiled or 0) ~= 0 or (d.rejected or 0) ~= 0 then
    pass = false
    reason = "unexpected_compile_or_reject_on_run;d_run=" .. M.fmt_entry(d)
  elseif expect_deopt and (d.deopts or 0) < 1 then
    pass = false
    reason = "entry_deopt_counter_missing;d_run=" .. M.fmt_entry(d)
  elseif (not expect_deopt) and (d.deopts or 0) ~= 0 then
    pass = false
    reason = "unexpected_entry_deopt;d_run=" .. M.fmt_entry(d)
  else
    reason = "entry_run_counters_exact;d_run=" .. M.fmt_entry(d)
  end
  return M.crit(probe, phase, name, pass, reason)
end

-- Runtime guard failure classification: exact-PC deopt increments both
-- deopts and guard_failures; entry decline (pre-effect hooks/GC/etc.) is
-- separately counted by declined. Callers must still prove no replay and
-- exact effect-once state.
function M.guard_declined(d)
  if not d then return false end
  if (d.deopts or 0) > 0 and (d.guard_failures or 0) > 0 then return true end
  if (d.declined or 0) > 0 then return true end
  return false
end

function M.exact_deopt(d)
  if not d then return false end
  return (d.deopts or 0) > 0 and (d.guard_failures or 0) > 0 and
         (d.executed or 0) == 0 and (d.replays or 0) == 0
end

function M.pack_str(t, from)
  local vals = {}
  for i = from or 1, t.n do vals[#vals + 1] = stable(t[i], {}, 0) end
  return table.concat(vals, ",")
end

function M.pcall_capture(f, ...)
  local r = M.pack(pcall(f, ...))
  if r[1] then
    return "OK:n=" .. tostring(r.n - 1) .. ":" .. M.pack_str(r, 2)
  end
  return "ERR:" .. M.norm_addr(r[2])
end

function M.prepare_compile(meta)
  return function(vals, _o1, dmeta)
    local f = vals[1]
    meta.f = f
    local okc, res, cerr = M.compile_entry(f)
    meta.okc = okc; meta.res = res; meta.cerr = cerr
    M.record_compile(dmeta, f, okc, res, cerr)
    return nil
  end
end

function M.debug_unchanged(meta, dm)
  local f = dm.vals2 and dm.vals2[1] or meta.f
  local i2 = f and debug.getinfo(f, "S") or nil
  return meta.i0 and meta.i1 and i2 and
         meta.i0.what == "Lua" and meta.i1.what == "Lua" and i2.what == "Lua" and
         meta.i0.linedefined == meta.i1.linedefined and
         meta.i0.linedefined == i2.linedefined and
         meta.i0.lastlinedefined == meta.i1.lastlinedefined and
         meta.i0.lastlinedefined == i2.lastlinedefined and
         meta.dump0 == meta.dump1
end

function M.debug_stable(meta, dm)
  return M.debug_unchanged(meta, dm) and meta.okc == true
end

M.disable_harness_jit()

return M
