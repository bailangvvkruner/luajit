-- v3/ctfe/ctfe.lua
-- Compile-Time Evaluation (CTFE) prototype for LuaJIT v3 / issue #1092.
--
-- Pure Lua 5.1-compatible module.  Guest source is parsed by the host (so
-- v3 syntax such as //, bitwise operators, compound assignment, const and
-- named varargs is accepted), then executed in a fresh per-evaluation sandbox
-- whose globals are a strict read-only proxy over a whitelist of pure base,
-- math, string and table wrappers.  Host io/os/debug/ffi/require/load*/
-- collectgarbage/string.dump etc. are never exposed to guest code.
--
-- This is an experimental prototype, not a complete CTFE compiler/macro
-- system.  See v3/docs/CTFE_PROTOTYPE.md for the supported subset, rejection
-- list, resource model and integration path.
--
-- API (abbreviated; all failing calls raise catchable Lua errors):
--   ctfe.eval(source, opts)          -> values... (chunk or expression)
--   ctfe.eval_pack(source, opts)     -> { n=..., [1]=..., ... }
--   ctfe.evalfile(path, opts)        -> values... (read-only source file)
--   ctfe.is_pure(source, opts)       -> true | false, reason
--   ctfe.fold(source, opts)          -> deterministic Lua literal string
--   ctfe.serialize(value, opts)      -> deterministic Lua literal string
--   ctfe.to_json(value, opts)        -> deterministic JSON string
--   ctfe.new(opts)                   -> evaluator object with its own cache
--   ctfe.clear_cache()
--
-- CLI:
--   luajit v3/ctfe/ctfe.lua -e '1 + 2 * 3'
--   luajit v3/ctfe/ctfe.lua --fold 'string.rep("ab", 3)'
--   luajit v3/ctfe/ctfe.lua -f file.lua --steps 50000 --time 0.5

local M = {}

local VERSION = "0.1"

-- ---------------------------------------------------------------------------
-- Captured host primitives.  Guest code never receives these raw objects;
-- wrappers below are the only bridge.  Capturing locals also lets the module
-- keep working while the host string metatable is temporarily redirected.
-- ---------------------------------------------------------------------------
local host_type = type
local host_tostring = tostring
local host_tonumber = tonumber
local host_pcall = pcall
local host_error = error
local host_select = select
local host_setmetatable = setmetatable
local host_getmetatable = getmetatable
local host_rawget = rawget
local host_rawset = rawset
local host_rawequal = rawequal
local host_next = next
local host_ipairs = ipairs
local host_unpack = unpack or (table and table.unpack)
local host_loadstring = loadstring or load
local host_collectgarbage = collectgarbage
local host_setfenv = setfenv
local host_os = os
local host_io = io
local host_math = math
local host_string = string
local host_table = table
local host_debug = debug
local host_jit = jit
local host_clock = os and os.clock or nil
local host_math_huge = math and math.huge or (1 / 0)
local host_math_floor = math and math.floor or function(x) return x end
local host_math_min = math and math.min or function(a, b) if a < b then return a end return b end

local host_sbyte = string.byte
local host_schar = string.char
local host_sformat = string.format
local host_slen = string.len
local host_stable = string
local host_tconcat = table.concat
local host_tsort = table.sort
local host_alloc = collectgarbage
local host_debug_getinfo = debug and debug.getinfo
local host_debug_sethook = debug and debug.sethook
local host_debug_gethook = debug and debug.gethook
local host_io_open = io and io.open
local host_jit_off = jit and jit.off

local unpack = host_unpack
local select = host_select

local function pack(...)
  return { n = select("#", ...), ... }
end

local function unpack_pack(p)
  return unpack(p, 1, p.n)
end

-- Detect optional v3 GC memory APIs without hard dependency.
local HAS_ALLOCATED = false
local HAS_ALLOC_LIMIT = false
do
  local ok, v = host_pcall(host_collectgarbage, "allocated")
  if ok and host_type(v) == "number" then HAS_ALLOCATED = true end
  local ok2, v2 = host_pcall(host_collectgarbage, "getallocatorlimit")
  if ok2 and host_type(v2) == "number" then HAS_ALLOC_LIMIT = true end
end

-- ---------------------------------------------------------------------------
-- Defaults / options
-- ---------------------------------------------------------------------------
local DEFAULTS = {
  mode = "auto",          -- "auto" | "expr" | "chunk"
  name = "=ctfe",         -- chunk name used by loadstring/debug source
  max_steps = 200000,     -- VM-instruction budget (count-hook quanta)
  max_time = 1.0,         -- CPU seconds (false disables wall clock)
  max_depth = 64,         -- active guest call-frame limit (non-tail)
  max_mem = 1048576,      -- guest allocation budget in bytes (false disables)
  max_string = 65536,     -- max string size produced/accepted by safe APIs
  max_output = 65536,     -- max serialized result/output bytes
  max_source = 262144,    -- max source bytes
  max_values = 128,       -- max values per call/return/unpack
  max_cache_entries = 128,
  jit_off = true,         -- disable JIT for guest protos (hook reliability)
}

local MEM_HEADROOM = 2048

local function copy_table(t)
  local out = {}
  if t then
    for k, v in host_next, t do out[k] = v end
  end
  return out
end

local function normalize_limit(cfg, opts, key, default, allow_false, integer)
  local v = opts[key]
  if v == nil then v = default end
  if v == false and allow_false then
    cfg[key] = false
    return
  end
  if host_type(v) ~= "number" or v ~= v or v < 0 or v == host_math_huge then
    host_error("ctfe: invalid option '" .. key .. "'", 0)
  end
  if integer then v = host_math_floor(v) end
  cfg[key] = v
end

local function normalize_opts(opts)
  if opts ~= nil and host_type(opts) ~= "table" then
    host_error("ctfe: opts must be a table or nil", 0)
  end
  opts = opts or {}
  local cfg = {}
  local mode = opts.mode
  if mode == nil then mode = DEFAULTS.mode end
  if mode ~= "auto" and mode ~= "expr" and mode ~= "chunk" then
    host_error("ctfe: invalid option 'mode' (expected auto, expr or chunk)", 0)
  end
  cfg.mode = mode
  local name = opts.name
  if name == nil then name = DEFAULTS.name end
  if host_type(name) ~= "string" or #name == 0 then
    host_error("ctfe: invalid option 'name'", 0)
  end
  cfg.name = name
  normalize_limit(cfg, opts, "max_steps", DEFAULTS.max_steps, true, true)
  normalize_limit(cfg, opts, "max_time", DEFAULTS.max_time, true, false)
  normalize_limit(cfg, opts, "max_depth", DEFAULTS.max_depth, false, true)
  normalize_limit(cfg, opts, "max_mem", DEFAULTS.max_mem, true, true)
  normalize_limit(cfg, opts, "max_string", DEFAULTS.max_string, false, true)
  normalize_limit(cfg, opts, "max_output", DEFAULTS.max_output, false, true)
  normalize_limit(cfg, opts, "max_source", DEFAULTS.max_source, false, true)
  normalize_limit(cfg, opts, "max_values", DEFAULTS.max_values, false, true)
  normalize_limit(cfg, opts, "max_cache_entries", DEFAULTS.max_cache_entries, false, true)
  if opts.jit_off == nil then
    cfg.jit_off = DEFAULTS.jit_off
  else
    cfg.jit_off = opts.jit_off and true or false
  end
  return cfg
end

-- ---------------------------------------------------------------------------
-- Deterministic serializer (Lua literal + simple JSON)
-- ---------------------------------------------------------------------------
local function value_type_rank(t)
  if t == "number" then return 1 end
  if t == "string" then return 2 end
  if t == "boolean" then return 3 end
  return 0
end

local function key_less(a, b)
  local ra, rb = value_type_rank(host_type(a)), value_type_rank(host_type(b))
  if ra ~= rb then return ra < rb end
  if ra == 1 then return a < b end
  if ra == 2 then return a < b end
  if ra == 3 then
    if a == b then return false end
    return b == true
  end
  return false
end

local function quoted_length(s)
  local n = 2  -- surrounding quotes
  for i = 1, #s do
    local b = host_sbyte(s, i)
    if b == 34 or b == 92 or b == 10 or b == 13 or b == 9 then
      n = n + 2
    elseif b < 32 or b > 126 then
      n = n + 4
    else
      n = n + 1
    end
  end
  return n
end

local function quote_string(s)
  local out = { '"' }
  local n = 1
  for i = 1, #s do
    local b = host_sbyte(s, i)
    n = n + 1
    if b == 34 then out[n] = '\\"'
    elseif b == 92 then out[n] = '\\\\'
    elseif b == 10 then out[n] = '\\n'
    elseif b == 13 then out[n] = '\\r'
    elseif b == 9 then out[n] = '\\t'
    elseif b < 32 or b > 126 then out[n] = host_sformat("\\%03d", b)
    else out[n] = host_schar(b) end
  end
  out[n + 1] = '"'
  return host_tconcat(out)
end

local function format_number(n)
  if n ~= n then return "(0/0)" end
  if n == host_math_huge then return "(1/0)" end
  if n == -host_math_huge then return "(-1/0)" end
  if n == 0 then
    if 1 / n < 0 then return "(-0.0)" end
    return "0"
  end
  return host_sformat("%.17g", n)
end

local function add_budget(budget, amount)
  budget.used = budget.used + amount
  if budget.used > budget.max then
    host_error("ctfe: limit exceeded: output limit exceeded", 0)
  end
end

local function collect_sorted_keys(t, budget)
  local keys = {}
  local k = host_next(t)
  while k ~= nil do
    keys[#keys + 1] = k
    add_budget(budget, 2)
    k = host_next(t, k)
  end
  host_tsort(keys, key_less)
  return keys
end

local function serialize_key(k, cfg, budget)
  local t = host_type(k)
  if t == "number" then
    if k ~= k then host_error("ctfe: result not serializable: NaN table key", 0) end
    local s = format_number(k)
    add_budget(budget, #s)
    return s
  elseif t == "string" then
    if #k > cfg.max_string then
      host_error("ctfe: limit exceeded: string limit exceeded", 0)
    end
    add_budget(budget, quoted_length(k))
    return quote_string(k)
  elseif t == "boolean" then
    local s = k and "true" or "false"
    add_budget(budget, #s)
    return s
  end
  host_error("ctfe: result not serializable: table key type " .. t, 0)
end

local function serialize_value(v, cfg, seen, depth, budget)
  local t = host_type(v)
  if t == "nil" then
    add_budget(budget, 3)
    return "nil"
  elseif t == "boolean" then
    local s = v and "true" or "false"
    add_budget(budget, #s)
    return s
  elseif t == "number" then
    local s = format_number(v)
    add_budget(budget, #s)
    return s
  elseif t == "string" then
    if #v > cfg.max_string then
      host_error("ctfe: limit exceeded: string limit exceeded", 0)
    end
    add_budget(budget, quoted_length(v))
    return quote_string(v)
  elseif t == "table" then
    if depth > 128 then
      host_error("ctfe: result not serializable: table nesting too deep", 0)
    end
    if seen[v] then
      host_error("ctfe: result not serializable: cyclic table", 0)
    end
    if host_getmetatable(v) ~= nil then
      host_error("ctfe: result not serializable: table with metatable", 0)
    end
    seen[v] = true
    local keys = collect_sorted_keys(v, budget)
    local parts = {}
    local pn = 0
    for i = 1, #keys do
      local k = keys[i]
      local ks = serialize_key(k, cfg, budget)
      local vs = serialize_value(host_rawget(v, k), cfg, seen, depth + 1, budget)
      pn = pn + 1
      parts[pn] = "[" .. ks .. "]=" .. vs
      add_budget(budget, 2)
    end
    seen[v] = nil
    local s = "{" .. host_tconcat(parts, ",") .. "}"
    add_budget(budget, 1)
    return s
  end
  host_error("ctfe: result not serializable: unsupported type " .. t, 0)
end

local function normalize_serialize_opts(opts)
  if opts ~= nil and host_type(opts) ~= "table" then
    host_error("ctfe: opts must be a table or nil", 0)
  end
  opts = opts or {}
  local cfg = {}
  normalize_limit(cfg, opts, "max_string", DEFAULTS.max_string, false, true)
  normalize_limit(cfg, opts, "max_output", DEFAULTS.max_output, false, true)
  return cfg
end

local function serialize_with_cfg(value, cfg)
  local budget = { used = 0, max = cfg.max_output }
  return serialize_value(value, cfg, {}, 0, budget), budget
end

local function validate_results(packval, cfg)
  if packval.n > cfg.max_values then
    host_error("ctfe: limit exceeded: result count limit exceeded", 0)
  end
  local budget = { used = 0, max = cfg.max_output }
  local lits = {}
  for i = 1, packval.n do
    lits[i] = serialize_value(packval[i], cfg, {}, 0, budget)
    if i < packval.n then add_budget(budget, 1) end
  end
  return lits
end

-- JSON encoder (deterministic; independent from v3/serializer branch).
local function json_escape_length(s)
  local n = 2  -- surrounding quotes
  for i = 1, #s do
    local b = host_sbyte(s, i)
    if b == 34 or b == 92 or b == 8 or b == 12 or b == 10 or b == 13 or b == 9 then
      n = n + 2
    elseif b < 32 then
      n = n + 6
    else
      n = n + 1
    end
  end
  return n
end

local function json_escape(s)
  local out = { '"' }
  local n = 1
  for i = 1, #s do
    local b = host_sbyte(s, i)
    n = n + 1
    if b == 34 then out[n] = '\\"'
    elseif b == 92 then out[n] = "\\\\"
    elseif b == 8 then out[n] = "\\b"
    elseif b == 12 then out[n] = "\\f"
    elseif b == 10 then out[n] = "\\n"
    elseif b == 13 then out[n] = "\\r"
    elseif b == 9 then out[n] = "\\t"
    elseif b < 32 then out[n] = host_sformat("\\u%04x", b)
    else out[n] = host_schar(b) end
  end
  out[n + 1] = '"'
  return host_tconcat(out)
end

local function json_value(v, cfg, seen, depth, budget)
  local t = host_type(v)
  if t == "nil" then
    add_budget(budget, 4)
    return "null"
  elseif t == "boolean" then
    local s = v and "true" or "false"
    add_budget(budget, #s)
    return s
  elseif t == "number" then
    if v ~= v or v == host_math_huge or v == -host_math_huge then
      host_error("ctfe: JSON cannot represent non-finite number", 0)
    end
    local s = host_sformat("%.17g", v)
    add_budget(budget, #s)
    return s
  elseif t == "string" then
    if #v > cfg.max_string then
      host_error("ctfe: limit exceeded: string limit exceeded", 0)
    end
    add_budget(budget, json_escape_length(v))
    return json_escape(v)
  elseif t == "table" then
    if depth > 128 then
      host_error("ctfe: JSON nesting too deep", 0)
    end
    if seen[v] then
      host_error("ctfe: JSON cannot represent cyclic table", 0)
    end
    if host_getmetatable(v) ~= nil then
      host_error("ctfe: JSON cannot represent table with metatable", 0)
    end
    seen[v] = true
    local keys = collect_sorted_keys(v, budget)
    local all_array = true
    local maxn = 0
    for i = 1, #keys do
      local k = keys[i]
      if host_type(k) ~= "number" or k ~= host_math_floor(k) or k < 1 then
        all_array = false
        break
      end
      if k > maxn then maxn = k end
    end
    if all_array and maxn == #keys then
      local parts = {}
      for i = 1, maxn do
        parts[i] = json_value(host_rawget(v, i), cfg, seen, depth + 1, budget)
        add_budget(budget, 1)
      end
      seen[v] = nil
      local s = "[" .. host_tconcat(parts, ",") .. "]"
      add_budget(budget, 1)
      return s
    end
    local parts = {}
    local pn = 0
    for i = 1, #keys do
      local k = keys[i]
      if host_type(k) ~= "string" then
        host_error("ctfe: JSON object keys must be strings (got " .. host_type(k) .. ")", 0)
      end
      if #k > cfg.max_string then
        host_error("ctfe: limit exceeded: string limit exceeded", 0)
      end
      add_budget(budget, json_escape_length(k))
      local ks = json_escape(k)
      local vs = json_value(host_rawget(v, k), cfg, seen, depth + 1, budget)
      pn = pn + 1
      parts[pn] = ks .. ":" .. vs
      add_budget(budget, 2)
    end
    seen[v] = nil
    local s = "{" .. host_tconcat(parts, ",") .. "}"
    add_budget(budget, 1)
    return s
  end
  host_error("ctfe: JSON cannot represent type " .. t, 0)
end

-- Deep copy preserving shared (acyclic) table identity; used for cache entries.
local function clone_value(v, memo)
  if host_type(v) ~= "table" then return v end
  local hit = memo[v]
  if hit ~= nil then return hit end
  local c = {}
  memo[v] = c
  local k = host_next(v)
  while k ~= nil do
    local val = host_rawget(v, k)
    local ck = clone_value(k, memo)
    local cv = clone_value(val, memo)
    host_rawset(c, ck, cv)
    k = host_next(v, k)
  end
  return c
end

local function clone_pack(p)
  local memo = {}
  local out = { n = p.n }
  for i = 1, p.n do
    out[i] = clone_value(p[i], memo)
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Sandbox state / limit helpers
-- ---------------------------------------------------------------------------
local function mem_bytes()
  if HAS_ALLOCATED then
    return host_collectgarbage("allocated")
  end
  return host_collectgarbage("count") * 1024
end

local LIMIT_MESSAGES = {
  ["step limit exceeded"] = "ctfe: limit exceeded: step limit exceeded",
  ["time limit exceeded"] = "ctfe: limit exceeded: time limit exceeded",
  ["memory limit exceeded"] = "ctfe: limit exceeded: memory limit exceeded",
  ["recursion depth limit exceeded"] = "ctfe: limit exceeded: recursion depth limit exceeded",
  ["string limit exceeded"] = "ctfe: limit exceeded: string limit exceeded",
  ["result count limit exceeded"] = "ctfe: limit exceeded: result count limit exceeded",
}

local function abort(state, msg)
  if state.aborted then return end
  state.aborted = true
  state.abort_msg = LIMIT_MESSAGES[msg] or ("ctfe: limit exceeded: " .. msg)
  host_error(state.abort_msg, 0)
end

-- Check whether `extra` more bytes fit in the guest max_mem budget, using the
-- live LuaJIT allocation counter (or collectgarbage("count") fallback).
local function mem_over(state, extra)
  if not (state.mem_enabled and state.mem_ceiling) then return false end
  local cur = mem_bytes()
  if cur > state.mem_ceiling then return true end
  if extra ~= nil and extra > 0 then
    if extra ~= extra or extra > state.mem_ceiling - cur then return true end
  end
  return false
end

local function check_mem(state, extra)
  if mem_over(state, extra) then
    abort(state, "memory limit exceeded")
  end
end

local function guard(state)
  if state.aborted then
    host_error(state.abort_msg or "ctfe: limit exceeded", 0)
  end
  if state.deadline and host_clock and host_clock() > state.deadline then
    abort(state, "time limit exceeded")
  end
  check_mem(state, 0)
end

-- Check that a guest-created string value stays inside max_string.
local function check_string_size(state, s)
  if host_type(s) == "string" and #s > state.cfg.max_string then
    abort(state, "string limit exceeded")
  end
  return s
end

local function check_arg_string_size(state, s)
  if host_type(s) == "string" and #s > state.cfg.max_string then
    abort(state, "string limit exceeded")
  end
end

-- Valid string.format conversion letters (ASCII codes).
local FORMAT_CONV = {
  [65]=true,[97]=true, [67]=true,[99]=true, [68]=true,[100]=true,
  [69]=true,[101]=true, [70]=true,[102]=true, [71]=true,[103]=true,
  [73]=true,[105]=true, [79]=true,[111]=true, [80]=true,[112]=true,
  [81]=true,[113]=true, [83]=true,[115]=true, [85]=true,[117]=true,
  [88]=true,[120]=true,
}

-- Estimate a lower bound of the string.format result length. Return nil when
-- the format string is syntactically unusual and should be left to the host
-- implementation to diagnose or format. The estimate never exceeds the
-- eventual output length for a valid successful format, so prechecks cannot
-- reject a result that would have fit.
local function format_estimate_len(fmt, args)
  local flen = #fmt
  local i = 1
  local argi = 0
  local total = 0
  while i <= flen do
    local b = host_sbyte(fmt, i)
    if b == 0 then break end
    if b ~= 37 then
      total = total + 1
      i = i + 1
    else
      i = i + 1
      if i > flen then return nil end
      if host_sbyte(fmt, i) == 37 then
        total = total + 1
        i = i + 1
      else
        while i <= flen do
          local fb = host_sbyte(fmt, i)
          if fb == 45 or fb == 43 or fb == 32 or fb == 48 or fb == 35 then
            i = i + 1
          else break end
        end
        local width = 0
        local nd = 0
        while i <= flen and nd < 2 do
          local db = host_sbyte(fmt, i)
          if db >= 48 and db <= 57 then
            width = width * 10 + (db - 48)
            i = i + 1
            nd = nd + 1
          else break end
        end
        if i <= flen then
          local db = host_sbyte(fmt, i)
          if db >= 48 and db <= 57 then return nil end
        end
        local has_prec = false
        local prec = 0
        if i <= flen and host_sbyte(fmt, i) == 46 then
          has_prec = true
          i = i + 1
          nd = 0
          while i <= flen and nd < 2 do
            local db = host_sbyte(fmt, i)
            if db >= 48 and db <= 57 then
              prec = prec * 10 + (db - 48)
              i = i + 1
              nd = nd + 1
            else break end
          end
          if i <= flen then
            local db = host_sbyte(fmt, i)
            if db >= 48 and db <= 57 then return nil end
          end
        end
        if i > flen then return nil end
        local cb = host_sbyte(fmt, i)
        i = i + 1
        if not FORMAT_CONV[cb] then return nil end
        argi = argi + 1
        if argi > args.n then return nil end
        local arg = args[argi]
        local conv = host_schar(cb)
        if conv == "s" or conv == "S" then
          local slen
          if host_type(arg) == "string" then
            slen = #arg
          else
            slen = #host_tostring(arg)
          end
          if has_prec and slen > prec then slen = prec end
          if width > slen then slen = width end
          total = total + slen
        elseif conv == "q" or conv == "Q" then
          if host_type(arg) == "string" then
            total = total + quoted_length(arg)
          else
            total = total + #host_tostring(arg)
          end
        elseif conv == "c" or conv == "C" then
          if width > 1 then total = total + width else total = total + 1 end
        else
          local est = width
          if has_prec and prec > est then est = prec end
          if est < 1 then est = 1 end
          total = total + est
        end
      end
    end
  end
  return total
end

-- ---------------------------------------------------------------------------
-- Sandbox library construction
-- Returns libs (read-only proxy values), env (empty proxy table), strlib.
-- ---------------------------------------------------------------------------
local function build_sandbox(state)
  local cfg = state.cfg
  local libs = {}
  local strlib = {}
  local tablib = {}
  local mathlib = {}

  local function check_table(v, fname)
    if host_type(v) ~= "table" then
      host_error("ctfe: bad argument to '" .. fname .. "' (table expected, got " .. host_type(v) .. ")", 0)
    end
    return v
  end

  local function check_result_count(res, extra)
    if res.n > cfg.max_values + (extra or 0) then
      abort(state, "result count limit exceeded")
    end
    return res
  end

  local function safe_next(t, k)
    guard(state)
    check_table(t, "next")
    local nk, nv = host_next(t, k)
    guard(state)
    return nk, nv
  end

  local function safe_pcall(f, ...)
    guard(state)
    local res = pack(host_pcall(f, ...))
    if state.aborted then
      host_error(state.abort_msg or "ctfe: limit exceeded", 0)
    end
    if not res[1] and state.mem_enabled and host_type(res[2]) == "string"
        and res[2] == "not enough memory" then
      abort(state, "memory limit exceeded")
    end
    guard(state)
    if res[1] then
      check_result_count(res, 1)
    end
    return unpack_pack(res)
  end

  local function safe_xpcall(f, handler, ...)
    guard(state)
    local args = pack(...)
    local res = pack(host_pcall(f, unpack(args, 1, args.n)))
    if state.aborted then
      host_error(state.abort_msg or "ctfe: limit exceeded", 0)
    end
    if not res[1] and state.mem_enabled and host_type(res[2]) == "string"
        and res[2] == "not enough memory" then
      abort(state, "memory limit exceeded")
    end
    if res[1] then
      guard(state)
      check_result_count(res, 1)
      return unpack_pack(res)
    end
    guard(state)
    local hres = pack(host_pcall(handler, res[2]))
    if state.aborted then
      host_error(state.abort_msg or "ctfe: limit exceeded", 0)
    end
    if not hres[1] then
      return false, "error in error handling"
    end
    return false, hres[2]
  end

  -- base subset -----------------------------------------------------------
  libs.type = function(v)
    guard(state)
    return host_type(v)
  end

  libs.tostring = function(v)
    guard(state)
    local t = host_type(v)
    if t == "string" then return v end
    if t == "number" or t == "boolean" or t == "nil" then
      return host_tostring(v)
    end
    host_error("ctfe: tostring on " .. t .. " is not deterministic", 0)
  end

  libs.tonumber = function(v, base)
    guard(state)
    local r
    if base == nil then
      r = host_tonumber(v)
    else
      r = host_tonumber(v, base)
    end
    guard(state)
    return r
  end

  libs.assert = function(...)
    guard(state)
    local args = pack(...)
    if not args[1] then
      local msg = args[2]
      if msg == nil then msg = "assertion failed!" end
      host_error(msg, 0)
    end
    guard(state)
    return unpack_pack(args)
  end

  libs.error = function(msg, level)
    guard(state)
    host_error(msg, 0)
  end

  libs.pcall = safe_pcall
  libs.xpcall = safe_xpcall

  libs.select = function(idx, ...)
    guard(state)
    return host_select(idx, ...)
  end

  libs.unpack = function(t, i, j)
    guard(state)
    check_table(t, "unpack")
    if i ~= nil and host_type(i) ~= "number" then
      host_error("ctfe: bad argument #2 to 'unpack' (number expected)", 0)
    end
    if j ~= nil and host_type(j) ~= "number" then
      host_error("ctfe: bad argument #3 to 'unpack' (number expected)", 0)
    end
    local lo = i or 1
    local hi = j
    if hi == nil then
      hi = #t
    end
    lo = host_math_floor(lo)
    hi = host_math_floor(hi)
    local count = hi - lo + 1
    if count > cfg.max_values then
      abort(state, "result count limit exceeded")
    end
    local res = pack(host_unpack(t, lo, hi))
    guard(state)
    check_result_count(res)
    return unpack_pack(res)
  end

  libs.next = safe_next

  libs.pairs = function(t)
    guard(state)
    check_table(t, "pairs")
    return safe_next, t, nil
  end

  libs.ipairs = function(t)
    guard(state)
    check_table(t, "ipairs")
    local function iter(tbl, idx)
      guard(state)
      local i = idx + 1
      local v = host_rawget(tbl, i)
      if v == nil then return nil end
      return i, v
    end
    return iter, t, 0
  end

  libs.rawget = function(t, k)
    guard(state)
    check_table(t, "rawget")
    local v = host_rawget(t, k)
    guard(state)
    return v
  end

  libs.rawset = function(t, k, v)
    guard(state)
    check_table(t, "rawset")
    host_rawset(t, k, v)
    guard(state)
    return t
  end

  libs.rawequal = function(a, b)
    guard(state)
    return host_rawequal(a, b)
  end

  libs._VERSION = "Lua 5.1"

  -- math subset -----------------------------------------------------------
  local math1_names = {
    "abs", "acos", "asin", "atan", "atan2", "ceil", "cos", "cosh",
    "deg", "exp", "floor", "fmod", "ldexp", "log", "log10", "max",
    "min", "pow", "rad", "sin", "sinh", "sqrt", "tan", "tanh",
  }
  local function wrap_math1(fn)
    return function(...)
      guard(state)
      local r = fn(...)
      guard(state)
      return r
    end
  end
  for i = 1, #math1_names do
    local nm = math1_names[i]
    local fn = host_math[nm]
    if host_type(fn) == "function" then
      mathlib[nm] = wrap_math1(fn)
    end
  end
  local function wrap_math2(fn)
    return function(...)
      guard(state)
      local a, b = fn(...)
      guard(state)
      return a, b
    end
  end
  if host_type(host_math.frexp) == "function" then
    mathlib.frexp = wrap_math2(host_math.frexp)
  end
  if host_type(host_math.modf) == "function" then
    mathlib.modf = wrap_math2(host_math.modf)
  end
  mathlib.pi = host_math.pi
  mathlib.huge = host_math.huge
  -- math.random/randomseed are intentionally absent (determinism).

  -- string subset ---------------------------------------------------------
  strlib.len = function(s)
    guard(state)
    check_arg_string_size(state, s)
    local r = host_stable.len(s)
    guard(state)
    return r
  end

  strlib.byte = function(s, i, j)
    guard(state)
    check_arg_string_size(state, s)
    -- Pre-check the result count to avoid a giant host return frame.
    if host_type(s) == "string" then
      local len = #s
      local ii = i or 1
      local jj = j or ii
      if host_type(ii) == "number" and host_type(jj) == "number" then
        ii = host_math_floor(ii)
        jj = host_math_floor(jj)
        if ii < 0 then ii = len + ii + 1 end
        if jj < 0 then jj = len + jj + 1 end
        if ii < 1 then ii = 1 end
        if jj > len then jj = len end
        local count = 0
        if jj >= ii then count = jj - ii + 1 end
        if count > cfg.max_values then
          abort(state, "result count limit exceeded")
        end
      end
    end
    local res = pack(host_stable.byte(s, i, j))
    guard(state)
    check_result_count(res)
    return unpack_pack(res)
  end

  strlib.char = function(...)
    guard(state)
    local nargs = host_select("#", ...)
    if nargs > cfg.max_string then
      abort(state, "string limit exceeded")
    end
    if nargs > 16 then check_mem(state, nargs) end
    local res = host_stable.char(...)
    guard(state)
    check_string_size(state, res)
    return res
  end

  strlib.sub = function(s, i, j)
    guard(state)
    check_arg_string_size(state, s)
    local r = host_stable.sub(s, i, j)
    guard(state)
    check_string_size(state, r)
    return r
  end

  strlib.rep = function(s, n)
    guard(state)
    check_arg_string_size(state, s)
    local rlen
    if host_type(s) == "string" and host_type(n) == "number" then
      if n < 0 then
        -- let host raise its normal bad argument error
      elseif #s * n > cfg.max_string then
        abort(state, "string limit exceeded")
      else
        rlen = #s * n
      end
    end
    if rlen and rlen > 64 then check_mem(state, rlen) end
    local r = host_stable.rep(s, n)
    guard(state)
    check_string_size(state, r)
    return r
  end

  strlib.lower = function(s)
    guard(state)
    check_arg_string_size(state, s)
    if host_type(s) == "string" and #s > 64 then check_mem(state, #s) end
    local r = host_stable.lower(s)
    guard(state)
    check_string_size(state, r)
    return r
  end

  strlib.upper = function(s)
    guard(state)
    check_arg_string_size(state, s)
    if host_type(s) == "string" and #s > 64 then check_mem(state, #s) end
    local r = host_stable.upper(s)
    guard(state)
    check_string_size(state, r)
    return r
  end

  strlib.reverse = function(s)
    guard(state)
    check_arg_string_size(state, s)
    if host_type(s) == "string" and #s > 64 then check_mem(state, #s) end
    local r = host_stable.reverse(s)
    guard(state)
    check_string_size(state, r)
    return r
  end

  strlib.find = function(s, pat, init, plain)
    guard(state)
    check_arg_string_size(state, s)
    check_arg_string_size(state, pat)
    local a, b = host_stable.find(s, pat, init, plain)
    guard(state)
    return a, b
  end

  strlib.match = function(s, pat, init)
    guard(state)
    check_arg_string_size(state, s)
    check_arg_string_size(state, pat)
    local res = pack(host_stable.match(s, pat, init))
    guard(state)
    check_result_count(res)
    for i = 1, res.n do check_string_size(state, res[i]) end
    return unpack_pack(res)
  end

  strlib.gmatch = function(s, pat)
    guard(state)
    check_arg_string_size(state, s)
    check_arg_string_size(state, pat)
    local iter = host_stable.gmatch(s, pat)
    guard(state)
    return function()
      guard(state)
      local res = pack(iter())
      guard(state)
      check_result_count(res)
      for i = 1, res.n do check_string_size(state, res[i]) end
      return unpack_pack(res)
    end
  end

  strlib.gsub = function(s, pat, repl, n)
    guard(state)
    check_arg_string_size(state, s)
    check_arg_string_size(state, pat)
    check_arg_string_size(state, repl)
    local r, count = host_stable.gsub(s, pat, repl, n)
    guard(state)
    check_string_size(state, r)
    return r, count
  end

  strlib.gfind = function(s, pat)
    return strlib.gmatch(s, pat)
  end

  strlib.format = function(fmt, ...)
    guard(state)
    check_arg_string_size(state, fmt)
    local args = pack(...)
    if args.n > cfg.max_values then
      abort(state, "result count limit exceeded")
    end
    for i = 1, args.n do
      local t = host_type(args[i])
      if t ~= "nil" and t ~= "boolean" and t ~= "number" and t ~= "string" then
        host_error("ctfe: string.format argument #" .. i .. " is not a deterministic primitive (" .. t .. ")", 0)
      end
      check_arg_string_size(state, args[i])
    end
    local est = format_estimate_len(fmt, args)
    if est then
      if est > cfg.max_string then
        abort(state, "string limit exceeded")
      end
      if est > 0 then check_mem(state, est) end
    end
    local r = host_stable.format(fmt, unpack(args, 1, args.n))
    guard(state)
    check_string_size(state, r)
    return r
  end

  -- string.dump and all other host string functions are intentionally absent.

  -- table subset ----------------------------------------------------------
  tablib.concat = function(t, sep, i, j)
    guard(state)
    check_table(t, "concat")
    local r = host_table.concat(t, sep, i, j)
    guard(state)
    check_string_size(state, r)
    return r
  end

  tablib.insert = function(t, ...)
    guard(state)
    check_table(t, "insert")
    host_table.insert(t, ...)
    guard(state)
  end

  tablib.remove = function(t, pos)
    guard(state)
    check_table(t, "remove")
    local r = host_table.remove(t, pos)
    guard(state)
    return r
  end

  tablib.sort = function(t, cmp)
    guard(state)
    check_table(t, "sort")
    host_table.sort(t, cmp)
    guard(state)
  end

  tablib.maxn = function(t)
    guard(state)
    check_table(t, "maxn")
    local r = host_table.maxn(t)
    guard(state)
    return r
  end

  tablib.getn = function(t)
    guard(state)
    check_table(t, "getn")
    local r = #t
    guard(state)
    return r
  end

  tablib.unpack = libs.unpack

  libs.math = mathlib
  libs.string = strlib
  libs.table = tablib
  libs._VERSION = "Lua 5.1"

  -- All globals live behind an empty read-only proxy.  Assigning any global
  -- (new or existing) hits __newindex and is rejected; unknown/forbidden
  -- globals hit __index and are rejected with an explicit message.
  local env = {}
  host_setmetatable(env, {
    __index = function(_, k)
      guard(state)
      local v = libs[k]
      if v ~= nil then return v end
      host_error("ctfe: disallowed global '" .. host_tostring(k) .. "'", 0)
    end,
    __newindex = function(_, k)
      host_error("ctfe: global assignment disallowed ('" .. host_tostring(k) .. "')", 0)
    end,
  })

  return libs, env, strlib
end

-- ---------------------------------------------------------------------------
-- Compilation and runtime lifecycle
-- ---------------------------------------------------------------------------
local function compile_source(source, cfg)
  if host_type(source) ~= "string" then
    host_error("ctfe: source must be a string", 0)
  end
  if #source > cfg.max_source then
    host_error("ctfe: limit exceeded: source limit exceeded", 0)
  end
  local fn, err
  if cfg.mode == "expr" then
    fn, err = host_loadstring("return " .. source, cfg.name)
    if not fn then
      host_error("ctfe: compile error: " .. host_tostring(err), 0)
    end
  elseif cfg.mode == "chunk" then
    fn, err = host_loadstring(source, cfg.name)
    if not fn then
      host_error("ctfe: compile error: " .. host_tostring(err), 0)
    end
  else
    local f1, e1 = host_loadstring("return " .. source, cfg.name)
    if f1 then
      fn = f1
    else
      local f2, e2 = host_loadstring(source, cfg.name)
      if f2 then
        fn = f2
      else
        host_error("ctfe: compile error: " .. host_tostring(e2 or e1), 0)
      end
    end
  end
  return fn
end

local function normalize_error(state, err)
  if state.aborted then
    return state.abort_msg or "ctfe: limit exceeded"
  end
  local t = host_type(err)
  if t == "string" then
    if err == "not enough memory" and state.mem_enabled then
      return "ctfe: limit exceeded: memory limit exceeded"
    end
    return err
  end
  if t == "number" or t == "boolean" or t == "nil" then
    return "ctfe: runtime error: " .. host_tostring(err)
  end
  return "ctfe: runtime error (" .. t .. ")"
end

local function make_key(source, cfg)
  local parts = {
    source, cfg.mode, cfg.name,
    host_tostring(cfg.max_steps), host_tostring(cfg.max_time),
    host_tostring(cfg.max_depth), host_tostring(cfg.max_mem),
    host_tostring(cfg.max_string), host_tostring(cfg.max_output),
    host_tostring(cfg.max_source), host_tostring(cfg.max_values),
    cfg.jit_off and "1" or "0",
  }
  local out = { "\0ctfe-cache-v1\0" }
  for i = 1, #parts do
    local p = parts[i]
    out[#out + 1] = #p
    out[#out + 1] = ":"
    out[#out + 1] = p
  end
  return host_tconcat(out)
end

local function cache_lookup(cache, key)
  if not cache then return nil end
  local entry = host_rawget(cache, key)
  if host_type(entry) == "table" and entry.pack ~= nil then
    return entry
  end
  return nil
end

local function cache_store(cache, key, p, lits, max_entries)
  if not cache then return end
  local count = 0
  local k = host_next(cache)
  while k ~= nil do
    count = count + 1
    k = host_next(cache, k)
  end
  if max_entries and max_entries >= 0 and count >= max_entries then
    -- Deterministic simple policy: clear when full (prototype cache).
    local keys = {}
    local kk = host_next(cache)
    while kk ~= nil do
      keys[#keys + 1] = kk
      kk = host_next(cache, kk)
    end
    for i = 1, #keys do
      host_rawset(cache, keys[i], nil)
    end
  end
  host_rawset(cache, key, {
    pack = clone_pack(p),
    lits = lits,
  })
end

-- Run guest code; returns packed results and serialized literals.
local function run_eval(source, opts, cache, cache_entries)
  local cfg = normalize_opts(opts)
  if host_type(source) ~= "string" then
    host_error("ctfe: source must be a string", 0)
  end
  if #source > cfg.max_source then
    host_error("ctfe: limit exceeded: source limit exceeded", 0)
  end

  local key = make_key(source, cfg)
  local hit = cache_lookup(cache, key)
  if hit then
    return clone_pack(hit.pack), hit.lits
  end

  local fn = compile_source(source, cfg)

  local state = {
    cfg = cfg,
    aborted = false,
    abort_msg = nil,
    steps = 0,
    active = false,
    finished = false,
    max_steps = cfg.max_steps,
    max_depth = cfg.max_depth,
  }

  local libs, env, strlib = build_sandbox(state)

  -- Set guest environment and disable JIT on all guest prototypes (including
  -- nested closures) so count/call debug hooks stay reliable and identical
  -- between default JIT and -joff runs.
  host_setfenv(fn, env)
  if cfg.jit_off and host_jit_off then
    host_pcall(host_jit_off, fn, true)
  end

  state.guest_source = cfg.name
  if host_debug_getinfo then
    local inf = host_debug_getinfo(fn, "S")
    if inf and inf.source then state.guest_source = inf.source end
  end
  state.scan_depth_on_count = source:match("%.%.%.[ \t\r\n]*[%a_]") ~= nil

  -- Quantization for the count hook.  LuaJIT count=1 has a hook-error
  -- unwinding quirk, so use at least 10 instructions per hook event.
  local quantum = 100
  if state.max_steps ~= false and state.max_steps < 1000 then
    quantum = 10
  end
  state.quantum = quantum

  local old_hook, old_mask, old_count
  if host_debug_gethook then
    old_hook, old_mask, old_count = host_debug_gethook()
  end

  local str_mt = host_getmetatable("")
  local saved_str_index
  local saved_str_mt = false
  if str_mt then
    saved_str_mt = true
    saved_str_index = host_rawget(str_mt, "__index")
  end

  local saved_limit = nil
  local limit_modified = false
  local mem_base = nil

  local function check_depth()
    if not host_debug_getinfo then return end
    local n = 0
    local lvl = 2
    local maxlvl = state.max_depth + 256
    while lvl <= maxlvl do
      local inf = host_debug_getinfo(lvl, "S")
      if not inf then break end
      if inf.source == state.guest_source then
        n = n + 1
        if n > state.max_depth then
          abort(state, "recursion depth limit exceeded")
        end
      end
      lvl = lvl + 1
    end
  end

  local function hook(ev)
    if state.finished or state.aborted or not state.active then return end
    if ev == "count" then
      if state.max_steps ~= false then
        state.steps = state.steps + state.quantum
        if state.steps > state.max_steps then
          abort(state, "step limit exceeded")
        end
      end
      if state.deadline and host_clock and host_clock() > state.deadline then
        abort(state, "time limit exceeded")
      end
      check_mem(state, 0)
      -- Named v3 vararg functions interact badly with LuaJIT debug call
      -- hooks (fixed params become nil), so sources using `...name` use a
      -- count-only hook and enforce recursion here instead.
      if state.scan_depth_on_count then
        check_depth()
      end
    elseif ev == "call" then
      if host_debug_getinfo then
        local inf2 = host_debug_getinfo(2, "S")
        if inf2 and inf2.source == state.guest_source then
          check_depth()
        end
      end
    end
  end

  -- Predefine all closures used during setup/cleanup/guest call before any
  -- allocator limit is installed, so cleanup itself cannot fail to allocate a
  -- closure while the host memory ceiling is active.
  local function restore_hook()
    if old_hook then
      host_debug_sethook(old_hook, old_mask, old_count)
    else
      host_debug_sethook()
    end
  end

  local function restore_str_mt()
    if saved_str_mt and str_mt then
      str_mt.__index = saved_str_index
    end
  end

  local function cleanup()
    state.active = false
    state.finished = true
    -- Release the allocator ceiling first, then restore the string metatable,
    -- and restore any host hook last so the caller's hook only sees normal host
    -- execution again.
    if limit_modified then
      host_pcall(host_collectgarbage, "setallocatorlimit", saved_limit)
      limit_modified = false
    end
    restore_str_mt()
    if host_debug_sethook then
      host_pcall(restore_hook)
    end
  end

  local function setup_resources()
    if cfg.max_mem ~= false then
      mem_base = mem_bytes()
      state.mem_base = mem_base
      state.mem_ceiling = mem_base + cfg.max_mem
      state.mem_enabled = true
      if HAS_ALLOC_LIMIT then
        local ok, old = host_pcall(host_collectgarbage, "getallocatorlimit")
        if ok and host_type(old) == "number" then
          saved_limit = old
          local target = state.mem_ceiling + MEM_HEADROOM
          if old ~= 0 and old < target then target = old end
          local ok2 = host_pcall(host_collectgarbage, "setallocatorlimit", target)
          if ok2 then limit_modified = true end
        end
      end
    else
      state.mem_enabled = false
    end
    if str_mt then
      str_mt.__index = strlib
    end
    if host_debug_sethook then
      if state.scan_depth_on_count then
        host_debug_sethook(hook, "", quantum)
      else
        host_debug_sethook(hook, "c", quantum)
      end
    end
  end

  local function call_guest()
    state.active = true
    local res = pack(fn())
    state.active = false
    return res
  end

  -- Set up host allocator ceiling and string metatable redirection under
  -- protected setup; cleanup is guaranteed on both success and error.
  local setup_ok, setup_err = host_pcall(setup_resources)
  if not setup_ok then
    cleanup()
    host_error("ctfe: sandbox setup failed: " .. host_tostring(setup_err), 0)
  end

  state.start = host_clock and host_clock() or 0
  if cfg.max_time ~= false and cfg.max_time ~= nil then
    state.deadline = state.start + cfg.max_time
  else
    state.deadline = nil
  end

  local call_ok, call_res = host_pcall(call_guest)
  cleanup()

  if not call_ok then
    host_error(normalize_error(state, call_res), 0)
  end

  local p = call_res
  local ok_ser, lits_or_err = host_pcall(validate_results, p, cfg)
  if not ok_ser then
    host_error(lits_or_err, 0)
  end
  local lits = lits_or_err

  cache_store(cache, key, p, lits, cache_entries)
  return p, lits
end

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------
local function resolve_cache(opts, default_cache, default_entries)
  if opts ~= nil and host_type(opts) ~= "table" then
    host_error("ctfe: opts must be a table or nil", 0)
  end
  local c = opts and opts.cache
  if c == false then return nil, 0 end
  if host_type(c) == "table" then
    local n = opts.cache_entries or default_entries or DEFAULTS.max_cache_entries
    return c, n
  end
  if c == true then
    local n = opts.cache_entries or default_entries or DEFAULTS.max_cache_entries
    return M._cache, n
  end
  if default_cache then
    local n = (opts and opts.cache_entries) or default_entries or DEFAULTS.max_cache_entries
    return default_cache, n
  end
  return nil, 0
end

function M.eval_pack(source, opts)
  local cache, entries = resolve_cache(opts, nil, nil)
  local p = run_eval(source, opts, cache, entries)
  return p
end

function M.eval(source, opts)
  local p = M.eval_pack(source, opts)
  return unpack_pack(p)
end

function M.evalfile(path, opts)
  if host_type(path) ~= "string" then
    host_error("ctfe: evalfile path must be a string", 0)
  end
  if not host_io_open then
    host_error("ctfe: host io unavailable for evalfile", 0)
  end
  local opts2 = copy_table(opts)
  local max_source = opts2.max_source
  if max_source == nil then max_source = DEFAULTS.max_source end
  if host_type(max_source) ~= "number" or max_source ~= max_source or max_source < 0 then
    host_error("ctfe: invalid option 'max_source'", 0)
  end
  local f, err = host_io_open(path, "rb")
  if not f then
    host_error("ctfe: evalfile: " .. host_tostring(err), 0)
  end
  local read_fn = f.read
  local ok_read, data = host_pcall(read_fn, f, host_math_floor(max_source) + 1)
  host_pcall(f.close, f)
  if not ok_read then
    host_error("ctfe: evalfile: " .. host_tostring(data), 0)
  end
  if data == nil then data = "" end
  if host_type(data) ~= "string" then
    host_error("ctfe: evalfile: read failed", 0)
  end
  if #data > max_source then
    host_error("ctfe: limit exceeded: source limit exceeded", 0)
  end
  if opts2.name == nil then opts2.name = "@" .. path end
  local p = M.eval_pack(data, opts2)
  return unpack_pack(p)
end

function M.fold(source, opts)
  local cache, entries = resolve_cache(opts, nil, nil)
  local p, lits = run_eval(source, opts, cache, entries)
  if p.n ~= 1 then
    host_error("ctfe: fold requires exactly one result value (got " .. host_tostring(p.n) .. ")", 0)
  end
  return lits[1]
end

function M.is_pure(source, opts)
  local ok, err = host_pcall(function()
    local cache, entries = resolve_cache(opts, nil, nil)
    run_eval(source, opts, cache, entries)
    return true
  end)
  if ok then return true end
  return false, host_tostring(err)
end

function M.serialize(value, opts)
  local cfg = normalize_serialize_opts(opts)
  local s = serialize_with_cfg(value, cfg)
  return s
end

function M.to_json(value, opts)
  if opts ~= nil and host_type(opts) ~= "table" then
    host_error("ctfe: opts must be a table or nil", 0)
  end
  local cfg = normalize_serialize_opts(opts or {})
  local budget = { used = 0, max = cfg.max_output }
  return json_value(value, cfg, {}, 0, budget)
end

function M.dump(...)
  local p = pack(...)
  local cfg = normalize_serialize_opts(nil)
  local out = {}
  for i = 1, p.n do
    out[i] = serialize_with_cfg(p[i], cfg)
  end
  return host_tconcat(out, "\t")
end

-- Module-level optional cache (used by opts.cache=true).
M._cache = {}

function M.clear_cache()
  local keys = {}
  local k = host_next(M._cache)
  while k ~= nil do
    keys[#keys + 1] = k
    k = host_next(M._cache, k)
  end
  for i = 1, #keys do host_rawset(M._cache, keys[i], nil) end
end

-- Evaluator object with its own cache (cache enabled by default).
function M.new(defaults)
  if defaults ~= nil and host_type(defaults) ~= "table" then
    host_error("ctfe: new opts must be a table or nil", 0)
  end
  defaults = defaults or {}
  local obj = {}
  local defaults_copy = copy_table(defaults)
  local obj_cache
  if host_type(defaults.cache) == "table" then
    obj_cache = defaults.cache
  elseif defaults.cache == false then
    obj_cache = nil
  else
    obj_cache = {}
  end
  local default_entries = defaults.cache_entries or DEFAULTS.max_cache_entries
  obj.stats = { hits = 0, misses = 0, evals = 0, errors = 0 }
  obj.cache_enabled = obj_cache ~= nil

  local function merged(opts)
    local o = copy_table(defaults_copy)
    if opts ~= nil then
      if host_type(opts) ~= "table" then
        host_error("ctfe: opts must be a table or nil", 0)
      end
      for k, v in host_next, opts do o[k] = v end
    end
    return o
  end

  local function eval_pack_with(objopts, source)
    local cache, entries
    local c = objopts.cache
    if c == false then
      cache = nil
      entries = 0
    elseif host_type(c) == "table" then
      cache = c
      entries = objopts.cache_entries or default_entries
    else
      cache = obj_cache
      entries = objopts.cache_entries or default_entries
    end
    if obj_cache and cache == obj_cache then
      local cfg = normalize_opts(objopts)
      local key = make_key(source, cfg)
      if cache_lookup(cache, key) then obj.stats.hits = obj.stats.hits + 1
      else obj.stats.misses = obj.stats.misses + 1 end
    end
    obj.stats.evals = obj.stats.evals + 1
    local ok, p, lits = host_pcall(run_eval, source, objopts, cache, entries)
    if not ok then
      obj.stats.errors = obj.stats.errors + 1
      host_error(p, 0)
    end
    return p, lits
  end

  obj.eval_pack = function(source, opts)
    local p = eval_pack_with(merged(opts), source)
    return p
  end

  obj.eval = function(source, opts)
    local p = eval_pack_with(merged(opts), source)
    return unpack_pack(p)
  end

  obj.evalfile = function(path, opts)
    local o = merged(opts)
    -- Read via module evalfile semantics but use this evaluator's cache.
    local p = (function()
      -- Reuse M.evalfile's read logic through a temporary read then eval_pack.
      local max_source = o.max_source or DEFAULTS.max_source
      if host_type(max_source) ~= "number" or max_source ~= max_source or max_source < 0 then
        host_error("ctfe: invalid option 'max_source'", 0)
      end
      local f, err = host_io_open(path, "rb")
      if not f then host_error("ctfe: evalfile: " .. host_tostring(err), 0) end
      local read_fn = f.read
      local ok_read, data = host_pcall(read_fn, f, host_math_floor(max_source) + 1)
      host_pcall(f.close, f)
      if not ok_read then host_error("ctfe: evalfile: " .. host_tostring(data), 0) end
      if data == nil then data = "" end
      if host_type(data) ~= "string" then host_error("ctfe: evalfile: read failed", 0) end
      if #data > max_source then host_error("ctfe: limit exceeded: source limit exceeded", 0) end
      if o.name == nil then o.name = "@" .. path end
      return eval_pack_with(o, data)
    end)()
    return unpack_pack(p)
  end

  obj.fold = function(source, opts)
    local p, lits = eval_pack_with(merged(opts), source)
    if p.n ~= 1 then
      host_error("ctfe: fold requires exactly one result value (got " .. host_tostring(p.n) .. ")", 0)
    end
    return lits[1]
  end

  obj.is_pure = function(source, opts)
    local ok, err = host_pcall(function()
      eval_pack_with(merged(opts), source)
      return true
    end)
    if ok then return true end
    return false, host_tostring(err)
  end

  obj.serialize = function(value, opts)
    local o = merged(opts)
    return M.serialize(value, o)
  end

  obj.to_json = function(value, opts)
    local o = merged(opts)
    return M.to_json(value, o)
  end

  obj.dump = function(...)
    return M.dump(...)
  end

  obj.clear_cache = function()
    if obj_cache then
      local keys = {}
      local k = host_next(obj_cache)
      while k ~= nil do
        keys[#keys + 1] = k
        k = host_next(obj_cache, k)
      end
      for i = 1, #keys do host_rawset(obj_cache, keys[i], nil) end
    end
  end

  return obj
end

-- ---------------------------------------------------------------------------
-- CLI
-- ---------------------------------------------------------------------------
local function cli_error(msg)
  host_error(msg, 0)
end

local function cli_main(argv)
  local opts = {}
  local action = nil
  local source = nil
  local path = nil
  local mode_json = false
  local i = 1
  while i <= #argv do
    local a = argv[i]
    if a == "-e" or a == "--eval" then
      i = i + 1
      if not argv[i] then cli_error("missing source after " .. a) end
      source = argv[i]
      action = action or "eval"
    elseif a == "--fold" then
      i = i + 1
      if not argv[i] then cli_error("missing expression after --fold") end
      source = argv[i]
      action = "fold"
    elseif a == "-f" or a == "--file" then
      i = i + 1
      if not argv[i] then cli_error("missing file after " .. a) end
      path = argv[i]
      action = action or "file"
    elseif a == "--json" then
      mode_json = true
      local nexta = argv[i + 1]
      if nexta and nexta:sub(1, 1) ~= "-" and action == nil then
        i = i + 1
        source = argv[i]
        action = "eval"
      end
    elseif a == "--mode" then
      i = i + 1
      if not argv[i] then cli_error("missing value after --mode") end
      opts.mode = argv[i]
    elseif a == "--steps" then
      i = i + 1
      opts.max_steps = host_tonumber(argv[i])
      if opts.max_steps == nil then cli_error("invalid --steps value") end
    elseif a == "--time" then
      i = i + 1
      opts.max_time = host_tonumber(argv[i])
      if opts.max_time == nil then cli_error("invalid --time value") end
    elseif a == "--depth" then
      i = i + 1
      opts.max_depth = host_tonumber(argv[i])
      if opts.max_depth == nil then cli_error("invalid --depth value") end
    elseif a == "--mem" then
      i = i + 1
      opts.max_mem = host_tonumber(argv[i])
      if opts.max_mem == nil then cli_error("invalid --mem value") end
    elseif a == "--string" then
      i = i + 1
      opts.max_string = host_tonumber(argv[i])
      if opts.max_string == nil then cli_error("invalid --string value") end
    elseif a == "--output" then
      i = i + 1
      opts.max_output = host_tonumber(argv[i])
      if opts.max_output == nil then cli_error("invalid --output value") end
    elseif a == "--cache" then
      opts.cache = true
    elseif a == "-h" or a == "--help" then
      io.write([[
Usage: luajit v3/ctfe/ctfe.lua [options] (-e CODE | --fold CODE | --json CODE | -f FILE)
Options:
  -e, --eval CODE     evaluate expression or chunk, print serialized results
  --fold CODE         evaluate single expression and print Lua literal
  --json CODE         evaluate and print deterministic JSON
  -f, --file FILE     evaluate Lua source file read-only
  --mode MODE         auto (default), expr or chunk
  --steps N           instruction budget (default 200000)
  --time SEC          CPU time budget in seconds (default 1.0)
  --depth N           guest frame recursion limit (default 64)
  --mem BYTES         guest allocation budget (default 1048576)
  --string BYTES      string size limit (default 65536)
  --output BYTES      serialized output size limit (default 65536)
  --cache             enable module-level result cache
  -h, --help          show this help
]])
      return 0
    else
      cli_error("unknown argument '" .. host_tostring(a) .. "' (try --help)")
    end
    i = i + 1
  end
  if not action then
    cli_error("no input given (try --help)")
  end
  if action == "fold" then
    io.write(M.fold(source, opts), "\n")
    return 0
  end
  local p
  if action == "file" then
    p = pack(M.evalfile(path, opts))
  else
    p = M.eval_pack(source, opts)
  end
  local out = {}
  for j = 1, p.n do
    if mode_json then
      out[j] = M.to_json(p[j], opts)
    else
      out[j] = M.serialize(p[j], opts)
    end
  end
  if p.n > 0 then
    io.write(host_tconcat(out, "\t"), "\n")
  end
  return 0
end

M.VERSION = VERSION

-- CLI detection: only when invoked as `.../ctfe.lua`, not when required or
-- dofile'd from tests/other scripts.
local is_cli = false
if host_type(arg) == "table" and host_type(arg[0]) == "string" then
  local a0 = arg[0]
  if a0 == "ctfe.lua" or a0:match("^ctfe%.lua$") or a0:match("[/\\]ctfe%.lua$") then
    is_cli = true
  end
end
if is_cli then
  local ok, rc = host_pcall(cli_main, arg)
  if not ok then
    local stderr = host_io and host_io.stderr
    if stderr and stderr.write then
      local msg = host_tostring(rc)
      if msg:sub(1, 6) ~= "ctfe: " then msg = "ctfe: " .. msg end
      stderr:write(msg, "\n")
    end
    host_os.exit(1)
  end
  host_os.exit(rc or 0)
end

return M
