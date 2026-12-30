-- Verifier-owned M12-S2 independent probe support library.
-- Exercises only the explicit runtime-only xi.m12s2 namespace on candidate
-- lanes; pure bytecode/oracle lanes use the official 2.1 binary without fork
-- APIs. Structured M12S2_* records are parsed fail-closed by compare_lanes.py.
local M = {}
local PREFIX = "M12S2_"
local MODULE_MAIN = debug.getinfo(1, "f").func

local function env_or(k, d)
  local ok, v = pcall(function() return os.getenv(k) end)
  if ok and v ~= nil and v ~= "" then return v end
  return d
end
M.getenv = function(k) return env_or(k, nil) end
M.lane = env_or("M12S2_LANE", "candidate_default")
M.control = env_or("M12S2_CONTROL", "")
M.is_oracle = (M.lane == "oracle") or (M.control == "oracle")
M.is_baseline = (M.control == "baseline") or (M.lane:match("^baseline_") ~= nil)
M.is_candidate = not M.is_oracle and not M.is_baseline

local okj, jit_mod = pcall(require, "jit")
M.jit = okj and jit_mod or nil
M.jit_initial_on = false
if M.jit and type(M.jit.status) == "function" then
  local ok, st = pcall(M.jit.status)
  M.jit_initial_on = ok and st == true
end
M.is_joff = M.is_candidate and
            (M.lane:match("_joff$") ~= nil or M.lane == "joff" or
             not M.jit_initial_on)
M.is_default = M.is_candidate and not M.is_joff
M.can_jit = M.is_default and M.jit ~= nil

local okju, ju_mod = pcall(require, "jit.util")
M.ju = okju and ju_mod or nil
local okx, xi_mod = pcall(require, "jit.xi")
M.xi = okx and xi_mod or nil
M.xi_present = M.xi ~= nil
M.checkhook = env_or("M12S2_CHECKHOOK_BUILT", "0") == "1" or
              env_or("M12S2_CHECKHOOK_COMPARE", "0") == "1"

M.m12s2 = nil
M.m12s1 = nil
M.m11s2 = nil
M.m11 = nil
if M.xi then
  if type(M.xi.m12s2) == "table" then M.m12s2 = M.xi.m12s2 end
  if type(M.xi.m12s1) == "table" then M.m12s1 = M.xi.m12s1 end
  if type(M.xi.m11s2) == "table" then M.m11s2 = M.xi.m11s2 end
  if type(M.xi.m11) == "table" then M.m11 = M.xi.m11 end
end

local function fn_of(tab, name)
  if type(tab) == "table" and type(tab[name]) == "function" then
    return tab[name]
  end
  return nil
end

M.entry_api = nil
M.stats_fn = nil
M.statsreset_fn = nil
M.entry_api_name = "UNAVAILABLE"
M.stats_source = "UNAVAILABLE"
M.legacy_api = nil
M.legacy_api_name = "UNAVAILABLE"
M.legacy_stats_fn = nil
M.legacy_statsreset_fn = nil
M.s2_api = nil
M.s2_api_name = "UNAVAILABLE"
M.s2_stats_fn = nil
M.s2_statsreset_fn = nil
M.s1_api = nil
M.s1_api_name = "UNAVAILABLE"
M.s1_stats_fn = nil
M.s1_statsreset_fn = nil

if M.is_candidate then
  M.entry_api = fn_of(M.m12s2, "optin")
  M.stats_fn = fn_of(M.m12s2, "stats")
  M.statsreset_fn = fn_of(M.m12s2, "statsreset")
  if M.entry_api then M.entry_api_name = "xi.m12s2.optin" end
  if M.stats_fn then M.stats_source = "xi.m12s2.stats" end
  M.legacy_api = fn_of(M.m11, "optin")
  if M.legacy_api then M.legacy_api_name = "xi.m11.optin" end
  M.legacy_stats_fn = fn_of(M.m11, "stats")
  M.legacy_statsreset_fn = fn_of(M.m11, "statsreset")
  M.s2_api = fn_of(M.m11s2, "optin")
  if M.s2_api then M.s2_api_name = "xi.m11s2.optin" end
  M.s2_stats_fn = fn_of(M.m11s2, "stats")
  M.s2_statsreset_fn = fn_of(M.m11s2, "statsreset")
  M.s1_api = fn_of(M.m12s1, "optin")
  if M.s1_api then M.s1_api_name = "xi.m12s1.optin" end
  M.s1_stats_fn = fn_of(M.m12s1, "stats")
  M.s1_statsreset_fn = fn_of(M.m12s1, "statsreset")
end

M.failures = 0
M.harness_errors = 0

local function safe_field(s)
  s = tostring(s)
  local out = {}
  for i = 1, #s do
    local b = s:byte(i)
    if b < 32 or b == 127 then out[#out + 1] = " "
    else out[#out + 1] = string.char(b) end
  end
  return table.concat(out)
end
M.safe = safe_field

local function allowed_byte(b)
  return (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or
         (b >= 97 and b <= 122) or b == 46 or b == 95 or b == 58 or
         b == 45 or b == 44 or b == 47 or b == 61 or b == 43 or b == 42 or
         b == 40 or b == 41 or b == 35 or b == 39 or b == 34 or b == 91 or
         b == 93 or b == 123 or b == 125 or b == 59 or b == 33 or b == 63 or
         b == 60 or b == 62 or b == 64 or b == 38
end

function M.enc(s)
  s = tostring(s)
  local out = {}
  for i = 1, #s do
    local b = s:byte(i)
    if allowed_byte(b) then out[#out + 1] = string.char(b)
    else out[#out + 1] = string.format("%%%02X", b) end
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

function M.crit(probe, phase, name, ok, reason)
  if ok then
    M.emit("CRIT", probe, phase, name, "PASS", reason or "ok")
  else
    M.failures = M.failures + 1
    M.emit("CRIT", probe, phase, name, "FAIL", reason or "failed")
  end
  return ok
end

function M.harness_error(probe, name, detail)
  M.harness_errors = M.harness_errors + 1
  io.stderr:write("M12S2_HARNESS_ERROR\t" .. safe_field(probe) .. "\t" ..
                  safe_field(name) .. "\t" .. safe_field(detail) .. "\n")
  io.stderr:flush()
  M.emit("HARNESS_ERROR", probe, name, M.enc(detail))
end

function M.finish(probe)
  M.emit("PROBE_DONE", probe, "failures=" .. tostring(M.failures),
         "harness_errors=" .. tostring(M.harness_errors), "lane=" .. M.lane)
  if M.harness_errors > 0 then os.exit(2) end
  if M.failures > 0 then os.exit(1) end
  os.exit(0)
end

function M.run(probe, body)
  if M.jit and type(M.jit.off) == "function" then pcall(M.jit.off, body) end
  local ok, err = xpcall(body, function(e)
    return tostring(e) .. "\n" .. debug.traceback("", 1)
  end)
  if not ok then M.harness_error(probe, "main", err) end
  M.finish(probe)
end

function M.pack(...) return { n = select("#", ...), ... } end
function M.unpackn(t, i, j) return unpack(t, i or 1, j or t.n) end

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
  if tv == "string" then return M.norm_addr(v) end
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

function M.disable_harness_jit(caller_main)
  if not M.jit or type(M.jit.off) ~= "function" then return end
  local seen = {}
  local function mark(f)
    if type(f) ~= "function" or seen[f] then return end
    seen[f] = true
    if not pcall(M.jit.off, f, true) then pcall(M.jit.off, f) end
  end
  if type(MODULE_MAIN) == "function" then mark(MODULE_MAIN) end
  for _, v in pairs(M) do
    if type(v) == "function" then mark(v) end
  end
  if type(caller_main) == "function" then mark(caller_main) end
end

-- Keep the default lane genuinely JIT-enabled while preventing harness calls
-- from accumulating hotcounts into traces that would bypass the runtime entry.
function M.arm_entry_call()
  if not M.can_jit or not M.jit then return end
  if type(debug) == "table" and type(debug.gethook) == "function" then
    local hok, hf = pcall(debug.gethook)
    if not hok or (hf ~= nil and hf ~= false) then return end
  end
  if type(M.jit.flush) == "function" then pcall(M.jit.flush) end
  if type(M.jit.off) == "function" then pcall(M.jit.off) end
  if type(M.jit.on) == "function" then pcall(M.jit.on) end
end

function M.load_src(label, src)
  local loader = loadstring or load
  local chunk, err = loader(src, "=" .. label)
  if not chunk then
    error("load_src failed label=" .. tostring(label) .. " err=" .. tostring(err))
  end
  return chunk
end

function M.fresh(label, src)
  local chunk = M.load_src(label, src)
  local ok, a, b, c, d, e, f = pcall(chunk)
  if not ok then
    error("fresh chunk failed label=" .. tostring(label) .. " err=" .. tostring(a))
  end
  return M.pack(a, b, c, d, e, f)
end

-- Call a function with exact result/error capture. Normalizes volatile hex
-- addresses but preserves all error text, line numbers, and values.
function M.call(fn, ...)
  M.arm_entry_call()
  local args = M.pack(...)
  local ok, res = pcall(function() return M.pack(fn(M.unpackn(args))) end)
  if not ok then return "ERR:" .. M.norm_addr(res) end
  if res.n == 1 then return "OK:" .. stable(res[1], {}, 0) end
  return "OK:" .. stable(res, {}, 0)
end

-- No-JIT-touch call for GC/allocator-limit-sensitive windows.
function M.raw_call_noarm(fn, ...)
  local args = M.pack(...)
  local ok, res = pcall(function() return M.pack(fn(M.unpackn(args))) end)
  if not ok then return false, M.norm_addr(res) end
  return true, res
end

function M.raw_call(fn, ...)
  M.arm_entry_call()
  local args = M.pack(...)
  local ok, res = pcall(function() return M.pack(fn(M.unpackn(args))) end)
  if not ok then return false, M.norm_addr(res) end
  return true, res
end

local STAT_KEYS = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
  "entry_postcommit_deopts", "entry_cat_commits", "entry_len_commits",
}
M.ENTRY_STAT_KEYS = STAT_KEYS
local FIELD_KEYS = {
  { "compiled", "entry_compiled" },
  { "rejected", "entry_rejected" },
  { "executed", "entry_executed" },
  { "deopts", "entry_deopts" },
  { "guard_failures", "entry_guard_failures" },
  { "replays", "entry_replays" },
  { "declined", "entry_declined" },
  { "postcommit_deopts", "entry_postcommit_deopts" },
  { "cat_commits", "entry_cat_commits" },
  { "len_commits", "entry_len_commits" },
}
local FIELD_ORDER = {
  "compiled", "rejected", "executed", "deopts", "guard_failures",
  "replays", "declined", "postcommit_deopts", "cat_commits", "len_commits",
}

local function read_raw(fn)
  local raw = {}
  if type(fn) ~= "function" then return raw, false end
  local ok, s = pcall(fn)
  if not ok or type(s) ~= "table" then return raw, false end
  for k, v in pairs(s) do
    if type(k) == "string" and type(v) == "number" then raw[k] = v end
  end
  return raw, true
end

function M.raw_stats() return read_raw(M.stats_fn) end
function M.legacy_raw_stats() return read_raw(M.legacy_stats_fn) end
function M.s2_raw_stats() return read_raw(M.s2_stats_fn) end
function M.s1_raw_stats() return read_raw(M.s1_stats_fn) end
function M.m2_raw_stats()
  return read_raw(M.xi and type(M.xi.stats) == "function" and M.xi.stats or nil)
end

function M.keys_exact(raw)
  local keys = {}
  for k, v in pairs(raw or {}) do
    if type(k) == "string" and type(v) == "number" then
      keys[#keys + 1] = k
    end
  end
  table.sort(keys)
  local want = {}
  for i = 1, #STAT_KEYS do want[i] = STAT_KEYS[i] end
  table.sort(want)
  if #keys ~= #want then return false end
  for i = 1, #want do if keys[i] ~= want[i] then return false end end
  return true
end

function M.entry_stats()
  local raw, got = M.raw_stats()
  local out = { raw = raw, available = false, complete = false, keys_exact = false,
                gaps = {} }
  for i = 1, #FIELD_ORDER do out[FIELD_ORDER[i]] = 0 end
  if not got then return out end
  local any = false
  for i = 1, #FIELD_KEYS do
    local f, k = FIELD_KEYS[i][1], FIELD_KEYS[i][2]
    local v = raw[k]
    if type(v) == "number" then
      any = true
      out[f] = v
    else
      out.gaps[#out.gaps + 1] = k
    end
  end
  out.available = any
  out.complete = (#out.gaps == 0)
  out.keys_exact = M.keys_exact(raw)
  return out
end

function M.stats_delta(a, b)
  a, b = a or {}, b or {}
  local r, gaps = {}, {}
  for i = 1, #FIELD_ORDER do
    local f = FIELD_ORDER[i]
    if type(a[f]) == "number" and type(b[f]) == "number" then
      r[f] = a[f] - b[f]
    else
      r[f] = 0
      gaps[#gaps + 1] = "delta_" .. f
    end
  end
  r.available = a.available == true and b.available == true
  r.complete = a.complete == true and b.complete == true and #gaps == 0
  r.keys_exact = a.keys_exact == true and b.keys_exact == true
  if not r.available then gaps[#gaps + 1] = "snapshot_unavailable" end
  if a.complete ~= true then gaps[#gaps + 1] = "snapshot_a_incomplete" end
  if b.complete ~= true then gaps[#gaps + 1] = "snapshot_b_incomplete" end
  if not r.keys_exact then gaps[#gaps + 1] = "raw_keys_not_exact" end
  r.gaps = gaps
  return r
end

function M.fmt_entry(s)
  if not s then return "nil" end
  local p = {
    "avail=" .. tostring(s.available), "complete=" .. tostring(s.complete),
    "keys=" .. tostring(s.keys_exact), "gaps=" .. table.concat(s.gaps or {}, "+"),
  }
  for i = 1, #FIELD_ORDER do
    p[#p + 1] = FIELD_ORDER[i] .. "=" .. tostring(s[FIELD_ORDER[i]] or 0)
  end
  return table.concat(p, ",")
end

function M.raw_keys_string(raw)
  local keys = {}
  for k, v in pairs(raw or {}) do
    if type(k) == "string" and type(v) == "number" then keys[#keys + 1] = k end
  end
  table.sort(keys)
  return table.concat(keys, ",")
end

function M.statsreset()
  if M.statsreset_fn then pcall(M.statsreset_fn) end
end
function M.legacy_statsreset()
  if M.legacy_statsreset_fn then pcall(M.legacy_statsreset_fn) end
end
function M.s2_statsreset()
  if M.s2_statsreset_fn then pcall(M.s2_statsreset_fn) end
end
function M.s1_statsreset()
  if M.s1_statsreset_fn then pcall(M.s1_statsreset_fn) end
end
function M.m2_statsreset()
  if M.xi and type(M.xi.statsreset) == "function" then pcall(M.xi.statsreset) end
end

-- Explicit M12-S2 opt-in. Success requires exact original identity.
function M.optin(f)
  if M.is_oracle or M.is_baseline then
    return false, nil, "UNAVAILABLE:oracle"
  end
  if type(f) ~= "function" then return false, nil, "NON_FUNCTION_INPUT" end
  if not M.entry_api then return false, nil, "UNAVAILABLE:xi_m12s2_optin" end
  local ok, res, err = pcall(M.entry_api, f)
  if not ok then return false, nil, "THREW:" .. tostring(res) end
  if res == f then return true, f, "identity" end
  if type(res) == "function" then return false, nil, "NON_IDENTITY_RETURN" end
  if res == false or res == nil then
    local msg = tostring(err or "")
    if msg == "" then msg = (res == false) and "FALSE" or "NIL_ERROR" end
    return false, nil, msg
  end
  return false, nil, "UNEXPECTED_RETURN:" .. type(res)
end

function M.must_optin(f, label)
  local okc, res, err = M.optin(f)
  if not okc or res ~= f then
    error((label or "optin") .. " failed: " .. tostring(err))
  end
  return f
end

function M.header(probe)
  M.emit("INFO", probe, "lane", M.lane)
  M.emit("INFO", probe, "can_jit", tostring(M.can_jit))
  M.emit("INFO", probe, "is_joff", tostring(M.is_joff))
  M.emit("INFO", probe, "xi_present", tostring(M.xi_present))
  M.emit("INFO", probe, "entry_api", tostring(M.entry_api_name))
  M.emit("INFO", probe, "stats_source", tostring(M.stats_source))
  M.emit("INFO", probe, "legacy_api", tostring(M.legacy_api_name))
  M.emit("INFO", probe, "s2_api", tostring(M.s2_api_name))
  M.emit("INFO", probe, "jit_enabled", tostring(M.jit_initial_on))
  local st = M.entry_stats()
  M.emit("INFO", probe, "entry_stats_available", tostring(st.available))
  M.emit("INFO", probe, "entry_stats_complete", tostring(st.complete))
  M.emit("INFO", probe, "entry_stats_init", M.fmt_entry(st))
  M.emit("INFO", probe, "raw_stats_keys", M.raw_keys_string(st.raw))
  if M.jit then M.emit("INFO", probe, "jit_version", tostring(M.jit.version or "unknown")) end
end

-- SHA-256 is not needed in Lua; probes emit records and comparator hashes them.
-- Deterministic pack helper for common differential scenarios.
function M.cmp_inputs(probe, phase, name, fo, fx, cases, fn_call)
  local okall = true
  for i = 1, #cases do
    local a, b = cases[i], cases[i + 1]
    local o = fn_call and fn_call(fo, a, b) or M.call(fo, a, b)
    local x = fn_call and fn_call(fx, a, b) or M.call(fx, a, b)
    if o ~= x then
      okall = false
      M.harness_error(probe, name .. "_diff_" .. tostring(i), "oracle=" .. tostring(o) .. " cand=" .. tostring(x))
      break
    end
  end
  return okall
end

return M
