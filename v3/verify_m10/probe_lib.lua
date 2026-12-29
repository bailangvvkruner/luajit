-- Verifier-owned CP5 #2 (M10) probe support library.
-- Pure Lua 5.1/LuaJIT-compatible; no candidate source imports; fail-closed
-- structured lines parsed by compare_lanes.py.
local M = {}

local function env_or(k, d)
  local ok, v = pcall(function()
    return os.getenv(k)
  end)
  if ok and v ~= nil and v ~= "" then return v end
  return d
end

-- Environment is read via os.getenv so container/owbuild lanes and direct
-- lane invocations observe the same CP5_* controls.
M.getenv = function(k)
  return env_or(k, nil)
end

M.lane = env_or("CP5_LANE", "candidate_default")
M.probe_override = env_or("CP5_PROBE_NAME", nil)
M.is_oracle = M.lane == "oracle" or env_or("CP5_CONTROL", "") == "oracle"
M.is_joff = M.lane == "candidate_joff" or M.lane == "baseline_joff" or
            M.lane:match("_joff$") ~= nil
M.is_default = M.lane == "candidate_default" or M.lane == "baseline_default" or
               M.lane:match("_default$") ~= nil
M.is_baseline = env_or("CP5_CONTROL", "") == "baseline" or
                M.lane:match("^baseline_") ~= nil
M.checkhook = env_or("CP5_CHECKHOOK_BUILT", "0") == "1" or
              env_or("CP5_CHECKHOOK_COMPARE", "0") == "1"
M.checkhook_compare_only = env_or("CP5_CHECKHOOK_COMPARE", "0") == "1"

local okj, jit_mod = pcall(require, "jit")
M.jit = okj and jit_mod or nil
local okju, ju_mod = pcall(require, "jit.util")
M.ju = okju and ju_mod or nil
local okx, xi_mod = pcall(require, "jit.xi")
M.xi = okx and xi_mod or nil
M.xi_present = M.xi ~= nil
M.xi_jit = (M.xi and type(M.xi.jit) == "table") and M.xi.jit or nil

M.can_jit = (not M.is_oracle) and (not M.is_joff) and M.jit ~= nil
M.has_callframe_api = M.xi_jit ~= nil and type(M.xi_jit.compile_callframe) == "function"

M.failures = 0
M.harness_errors = 0
M.fatal_count = 0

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

-- Reversible token codec: all whitespace/control/non-simple bytes -> %XX.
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

local function dec(s)
  return (s:gsub("%%(%x%x)", function(h)
    return string.char(tonumber(h, 16))
  end))
end
M.dec = dec

local function norm_addr(s)
  s = tostring(s)
  return (s:gsub("0x[0-9a-fA-F]+", "0xHEX"))
end
M.norm_addr = norm_addr

function M.emit(kind, probe, ...)
  local parts = { kind, safe_field(probe) }
  for i = 1, select("#", ...) do
    parts[#parts + 1] = safe_field(select(i, ...))
  end
  io.write(table.concat(parts, "\t"), "\n")
  io.flush()
end

function M.info(probe, key, val)
  M.emit("CP5_INFO", probe, key, val == nil and "nil" or tostring(val))
end

function M.sem(probe, name, value)
  M.emit("CP5_SEM", probe, name, M.enc(value))
end

function M.hook(probe, name, key, value)
  M.emit("CP5_HOOK", probe, name, key, M.enc(value))
end

function M.baseline(probe, name, detail)
  M.emit("CP5_BASELINE", probe, name, M.enc(detail))
end

function M.crit(probe, p, name, ok, reason)
  if ok then
    M.emit("CP5_CRITERION", probe, p, name, "PASS", reason or "ok")
  else
    M.failures = M.failures + 1
    M.emit("CP5_CRITERION", probe, p, name, "FAIL", reason or "failed")
  end
  return ok
end

function M.harness_error(probe, name, detail)
  M.harness_errors = M.harness_errors + 1
  io.stderr:write("CP5_HARNESS_ERROR\t" .. safe_field(probe) .. "\t" ..
                  safe_field(name) .. "\t" .. safe_field(detail) .. "\n")
  io.stderr:flush()
  M.emit("CP5_HARNESS_ERROR", probe, name, M.enc(detail))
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
  M.emit("CP5_PROBE_DONE", probe, "failures=" .. tostring(M.failures),
         "harness_errors=" .. tostring(M.harness_errors), "lane=" .. M.lane)
  if M.harness_errors > 0 then os.exit(2) end
  os.exit(0)
end

function M.pack(...)
  return { n = select("#", ...), ... }
end

function M.unpackn(t, i, j)
  return unpack(t, i or 1, j or t.n)
end

function M.orig_of(f)
  if type(f) ~= "function" then return f end
  local ok, info = pcall(debug.getinfo, f, "S")
  if ok and info and info.what == "C" then
    local ok2, _, o = pcall(debug.getupvalue, f, 1)
    if ok2 and type(o) == "function" then return o end
  end
  return f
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
    return string.format("%q", norm_addr(v))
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

function M.capture(fn, ...)
  local args = M.pack(...)
  local ok, a, b, c, d = pcall(fn, M.unpackn(args))
  if not ok then
    return "ERR:" .. norm_addr(a)
  end
  return "OK:" .. stable({ n = 4, a, b, c, d }, {}, 0)
end

function M.capture_multi(fn, ...)
  local args = M.pack(...)
  local ok, res = pcall(function()
    return M.pack(fn(M.unpackn(args)))
  end)
  if not ok then return "ERR:" .. norm_addr(res) end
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

function M.stats_js()
  if not M.xi_jit or type(M.xi_jit.stats) ~= "function" then
    return { attempts = 0, rejections = 0, built = 0, aborts = 0,
             callframe_compiled = 0, callframe_rejects = 0,
             callframe_built = 0, callframe_aborts = 0,
             last_reject_token = 0 }
  end
  local ok, s = pcall(M.xi_jit.stats)
  if not ok or type(s) ~= "table" then
    return { attempts = 0, rejections = 0, built = 0, aborts = 0,
             callframe_compiled = 0, callframe_rejects = 0,
             callframe_built = 0, callframe_aborts = 0,
             last_reject_token = 0 }
  end
  return {
    attempts = s.compile_attempts or 0,
    rejections = s.compile_rejections or 0,
    built = s.trace_built or 0,
    aborts = s.trace_aborts or 0,
    callframe_compiled = s.callframe_compiled or 0,
    callframe_rejects = s.callframe_rejects or 0,
    callframe_built = s.callframe_trace_built or 0,
    callframe_aborts = s.callframe_trace_aborts or 0,
    last_reject_token = s.last_reject_token or 0,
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

function M.fmt_js(d)
  return table.concat({ d.attempts or 0, d.rejections or 0,
    d.built or 0, d.aborts or 0, d.callframe_compiled or 0,
    d.callframe_rejects or 0, d.callframe_built or 0,
    d.callframe_aborts or 0, d.last_reject_token or 0 }, "/")
end

function M.fmt_vm(d)
  return table.concat({ d.trace_count or 0, d.ir or 0, d.mcode or 0,
    d.abort or 0, d.black or 0, d.penalty or 0 }, "/")
end

function M.statsreset()
  if M.xi then
    if type(M.xi.statsreset) == "function" then pcall(M.xi.statsreset) end
    if M.xi_jit and type(M.xi_jit.statsreset) == "function" then
      pcall(M.xi_jit.statsreset)
    end
  end
  if M.ju and type(M.ju.statsreset) == "function" then pcall(M.ju.statsreset) end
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

function M.with_jit_off(fn)
  local was_on = M.can_jit and M.jit and M.jit.status()
  if M.jit then pcall(M.jit.off) end
  local res = M.pack(pcall(fn))
  if was_on and M.can_jit and M.jit then pcall(M.jit.on) end
  if not res[1] then error(res[2], 0) end
  return unpack(res, 2, res.n)
end

function M.trace_of(f)
  if not M.ju or type(M.ju.funcinfo) ~= "function" or type(f) ~= "function" then
    return 0
  end
  local ok, fi = pcall(M.ju.funcinfo, f)
  if not ok or type(fi) ~= "table" then return 0 end
  return fi.trace or 0
end

-- Inspect raw snapshot maps through the existing jit.util API. Frame-coded
-- snapshot slots carry SNAP_FRAME (0x010000, equal to TREF_FRAME). The public
-- traceinfo table intentionally does not expose framedepth directly, so we
-- count frame-flagged snapshot map entries as the observable frame proof.
function M.audit_frame_snapshots(f)
  -- LJ_FR2 slot 1 carries a synthetic SNAP_FRAME|SNAP_NORESTORE link marker
  -- in every frame snapshot. It is not an inlined frame proof; count it
  -- separately and require at least one real frame-coded slot (slot != 1).
  local res = { tr = 0, nexit = 0, map_entries = 0, frame_entries = 0,
                link_frame_entries = 0, snaps_with_frame = 0, valid = false,
                snaps_valid = 0 }
  if not M.ju or type(M.ju.tracesnap) ~= "function" then return res end
  local tr = M.trace_of(f)
  res.tr = tr
  if tr == 0 then return res end
  local ok, ti = pcall(M.ju.traceinfo, tr)
  if not ok or type(ti) ~= "table" then return res end
  local nexit = tonumber(ti.nexit) or 0
  res.nexit = nexit
  for sn = 0, nexit - 1 do
    local pok, map = pcall(M.ju.tracesnap, tr, sn)
    if pok and type(map) == "table" then
      res.snaps_valid = res.snaps_valid + 1
      local has = false
      for k, v in pairs(map) do
        if type(k) == "number" and k >= 2 and type(v) == "number" then
          local slot = math.floor(v / 16777216) % 256
          if slot ~= 255 then
            res.map_entries = res.map_entries + 1
            local flags = v - slot * 16777216
            if math.floor(flags / 65536) % 2 == 1 then
              if slot == 1 then
                res.link_frame_entries = res.link_frame_entries + 1
              else
                res.frame_entries = res.frame_entries + 1
                has = true
              end
            end
          end
        end
      end
      if has then res.snaps_with_frame = res.snaps_with_frame + 1 end
    end
  end
  res.valid = res.nexit > 0 and res.snaps_valid == res.nexit and
              res.frame_entries > 0
  return res
end

function M.frame_string(a)
  return "tr=" .. tostring(a.tr) .. ",nexit=" .. tostring(a.nexit) ..
    ",snaps_valid=" .. tostring(a.snaps_valid) ..
    ",entries=" .. tostring(a.map_entries) .. ",frames=" ..
    tostring(a.frame_entries) .. ",links=" ..
    tostring(a.link_frame_entries) .. ",snaps=" .. tostring(a.snaps_with_frame)
end

function M.audit_trace(f)
  local out = { tr = 0, nins = 0, valid = false, nastore = 0, nhstore = 0,
                nustore = 0, nbarrier = 0, nforbid = 0, nalloc = 0,
                maxop = -1, bad_rows = 0,
                has_loop = false, has_frame_ref = false }
  local tr = M.trace_of(f)
  out.tr = tr
  if not M.ju or type(M.ju.traceinfo) ~= "function" or type(M.ju.traceir) ~= "function" then
    return out
  end
  if tr == 0 then return out end
  local ok, ti = pcall(M.ju.traceinfo, tr)
  if not ok or type(ti) ~= "table" then return out end
  out.nins = ti.nins or 0
  out.valid = out.nins > 0
  for i = 1, out.nins do
    local okr, m, ot, op1, op2, prev = pcall(M.ju.traceir, tr, i)
    if okr and type(m) == "number" and type(ot) == "number" then
      local op = math.floor(ot / 256)
      if op > out.maxop then out.maxop = op end
      if op == 17 then out.has_loop = true end
      if op == 74 then out.nastore = out.nastore + 1 end
      if op == 75 then out.nhstore = out.nhstore + 1 end
      if op == 76 then out.nustore = out.nustore + 1 end
      if op == 88 or op == 89 or op == 90 then out.nbarrier = out.nbarrier + 1 end
      if op >= 79 and op <= 87 then out.nalloc = out.nalloc + 1 end
      if op < 0 or op > 100 then out.nforbid = out.nforbid + 1 end
    else
      out.bad_rows = out.bad_rows + 1
    end
  end
  return out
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

function M.compile_callframe(f)
  -- Returns ok(boolean), value_or_nil, error_or_status_tag.
  -- On success: (true, f, "identity"). On reject: (false, nil, error msg).
  if not M.has_callframe_api then
    return false, nil, "UNAVAILABLE:compile_callframe"
  end
  local ok, res, err = pcall(M.xi_jit.compile_callframe, f)
  if not ok then
    return false, nil, tostring(res)
  end
  if type(res) == "function" then
    if res == f then
      return true, res, "identity"
    end
    return false, nil, "NON_IDENTITY_RETURN"
  end
  if res then
    return false, nil, "TRUTHY_NON_FUNCTION_RETURN"
  end
  local msg = tostring(err or "")
  if msg == "" then msg = "NIL_ERROR" end
  return false, nil, msg
end

function M.compile_legacy_m2(f)
  if not M.xi or type(M.xi.compile) ~= "function" then
    return false, nil, "UNAVAILABLE:xi.compile"
  end
  local ok, res, err = pcall(M.xi.compile, f)
  if not ok then
    return false, nil, tostring(res)
  end
  if type(res) == "function" then
    return true, res, "wrapper"
  end
  if res then
    return false, nil, "TRUTHY_NON_FUNCTION_RETURN"
  end
  local msg = tostring(err or "")
  if msg == "" then msg = "NIL_ERROR" end
  return false, nil, msg
end

function M.compile_legacy_xijit(f)
  if not M.xi_jit or type(M.xi_jit.compile) ~= "function" then
    return false, nil, "UNAVAILABLE:xi.jit.compile"
  end
  local ok, res, err = pcall(M.xi_jit.compile, f)
  if not ok then
    return false, nil, tostring(res)
  end
  if type(res) == "function" then
    return true, res, "wrapper"
  end
  if res then
    return false, nil, "TRUTHY_NON_FUNCTION_RETURN"
  end
  local msg = tostring(err or "")
  if msg == "" then msg = "NIL_ERROR" end
  return false, nil, msg
end

-- Explicit rejection checks: harness sentinel strings are not reject tokens.
function M.is_explicit_reject(err, require_v5_format)
  if type(err) ~= "string" or err == "" then return false end
  if err == "NIL_ERROR" or err == "threw" or
     err:match("^UNAVAILABLE") or err:match("^NON_IDENTITY_RETURN") or
     err:match("^TRUTHY_NON_FUNCTION_RETURN") or
     err:match("^NON_FUNCTION_RETURN") then
    return false
  end
  if require_v5_format then
    return err:match("^XI_CF_REJ_[A-Z_]+:") ~= nil
  end
  return true
end

function M.is_v5_attach_reject(err)
  if type(err) ~= "string" or err == "" then return false end
  if err == "NIL_ERROR" or err == "threw" or
     err:match("^UNAVAILABLE") or err:match("^NON_IDENTITY_RETURN") or
     err:match("^TRUTHY_NON_FUNCTION_RETURN") or err:match("^NON_FUNCTION_RETURN") then
    return false
  end
  return err:match("^XI v5 callframe preload rejected:") ~= nil
end

function M.is_v5_m2_reject(err)
  if type(err) ~= "string" or err == "" then return false end
  if err:match("^XI_CF_REJ_") then return true end
  return err:find("callframe sidecar rejected by legacy", 1, true) ~= nil or
         err:find("callframe sidecar rejected") ~= nil
end

-- Shared two-pass runner: pass 1 is a fresh, JIT-off local interpreter oracle;
-- pass 2 is a fresh chunk under the lane JIT policy (oracle lane stays off) and
-- optional prepare hook. Both runner invocations occur at the exact same Lua
-- call site line so tracebacks/chunk names call stacks are genuinely
-- equivalent across candidate default, candidate -joff, oracle and local pass1.
function M._call_runner(runner, vals)
  return runner(vals)
end

function M.dual_run(probe, label, src, runner, prepare)
  local was_on = (M.can_jit and M.jit and M.jit.status()) and true or false
  local outs = {}
  local meta = { passes = 0 }
  for pass = 1, 2 do
    if M.jit then pcall(M.jit.off) end
    M.reset()
    if pass == 1 and M.jit then pcall(M.jit.off) end
    local vals = M.fresh(probe, label, src)
    local st0 = { m2 = M.stats_m2(), js = M.stats_js(), vm = M.stats_vm() }
    local runvals = vals
    local prep = nil
    if pass == 2 and prepare then
      prep = prepare(vals, outs[1])
      if prep ~= nil then runvals = prep end
    end
    local st1 = { m2 = M.stats_m2(), js = M.stats_js(), vm = M.stats_vm() }
    outs[pass] = M._call_runner(runner, runvals)
    local st2 = { m2 = M.stats_m2(), js = M.stats_js(), vm = M.stats_vm() }
    if pass == 2 then
      meta.passes = 2
      meta.vals2 = vals
      meta.runvals = runvals
      meta.prep = prep
      meta.st0 = st0; meta.st1 = st1; meta.st2 = st2
      meta.d_compile = {
        m2 = M.delta(st1.m2, st0.m2),
        js = M.delta(st1.js, st0.js),
        vm = M.delta(st1.vm, st0.vm),
      }
      meta.d_run = {
        m2 = M.delta(st2.m2, st1.m2),
        js = M.delta(st2.js, st1.js),
        vm = M.delta(st2.vm, st1.vm),
      }
      meta.d_total = {
        m2 = M.delta(st2.m2, st0.m2),
        js = M.delta(st2.js, st0.js),
        vm = M.delta(st2.vm, st0.vm),
      }
      meta.tr_after = M.trace_of(runvals[1])
      meta.tr_orig = M.trace_of(vals[1])
    end
  end
  if M.jit then
    if was_on then pcall(M.jit.on) else pcall(M.jit.off) end
  end
  return outs[1], outs[2], meta, meta.vals2
end

-- Build a deterministic sequential error + normalized traceback string.
function M.error_capture(fn)
  local handler = function(msg)
    local tb = debug.traceback("", 1)
    return tostring(msg) .. "||" .. norm_addr(tb)
  end
  local ok, res = xpcall(fn, handler)
  if ok then
    return "OK:" .. stable(res, {}, 0)
  end
  return "ERR:" .. norm_addr(res)
end

-- Run a source case completely fresh with JIT disabled (local oracle lane
-- inside candidate probes); restore JIT state/traces after.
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
  M.emit("CP5_INFO", probe, "lane", M.lane)
  M.emit("CP5_INFO", probe, "can_jit", tostring(M.can_jit))
  M.emit("CP5_INFO", probe, "xi_present", tostring(M.xi_present))
  M.emit("CP5_INFO", probe, "callframe_api", tostring(M.has_callframe_api))
  if M.jit then
    M.emit("CP5_INFO", probe, "jit_version", tostring(M.jit.version or "unknown"))
    M.emit("CP5_INFO", probe, "jit_status", tostring(M.jit.status()))
  end
end

function M.exit(probe)
  M.finish(probe)
end

return M
