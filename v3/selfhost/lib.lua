-- v3/selfhost/lib.lua
-- Self-hosted standard library subset implemented in Lua (pure Lua 5.1).
-- Only a small bootstrap floor is captured from the enclosing runtime:
--   type, tostring, tonumber, error, select, unpack, pcall, print,
--   next, rawget, rawset, rawequal, collectgarbage,
--   string.byte/char/sub/len/rep/format,
--   math.floor/ceil/abs/sqrt/sin/cos/tan/asin/acos/atan/atan2/exp/log/log10/
--        pow/fmod/modf/frexp/ldexp/huge/pi
-- Everything else is Lua code below: base wrappers, tostring metamethod,
-- tonumber with base, pcall/xpcall/assert/error with partial guest location,
-- pairs/ipairs, string case/pattern engine (supports classes, sets, captures
-- including position captures and %1..%9 backrefs, %b and %f, quantifiers,
-- anchoring, gsub/gmatch; bounded by PAT_WORK_LIMIT=60000 and
-- PAT_DEPTH_LIMIT=180), table.*/math.min/max/random, metatable protection.
-- string.format validates C-printf flags/width/precision and supported
-- directives in Lua, then delegates actual conversion to the captured
-- string.format primitive (exact %d/%i/%u/%o/%x/%X/%c/%s/%q/%e/%E/%f/%g/%G
-- for the enclosing runtime; %s does not call a guest __tostring) and strips
-- host paths from errors before adding guest call location. Unsupported
-- directives are rejected explicitly. Script-level runtime errors carry a
-- chunk:line prefix when statement line metadata is available; variable
-- names, full traceback and error(msg, level>=2) are not implemented.
--
-- lib.make(vm) returns a fresh guest globals table G wired to vm.

local p_type = type
local p_tostring = tostring
local p_tonumber = tonumber
local p_error = error
local p_select = select
local p_unpack = unpack
local p_pcall = pcall
local p_print = print
local p_next = next
local p_rawget = rawget
local p_rawset = rawset
local p_rawequal = rawequal
local p_collectgarbage = collectgarbage

local p_string_byte = string.byte
local p_string_char = string.char
local p_string_sub = string.sub
local p_string_len = string.len
local p_string_rep = string.rep
local p_string_format = string.format

local p_math_floor = math.floor
local p_math_ceil = math.ceil
local p_math_abs = math.abs
local p_math_sqrt = math.sqrt
local p_math_sin = math.sin
local p_math_cos = math.cos
local p_math_tan = math.tan
local p_math_asin = math.asin
local p_math_acos = math.acos
local p_math_atan = math.atan
local p_math_atan2 = math.atan2
local p_math_exp = math.exp
local p_math_log = math.log
local p_math_log10 = math.log10
local p_math_pow = math.pow
local p_math_fmod = math.fmod
local p_math_modf = math.modf
local p_math_frexp = math.frexp
local p_math_ldexp = math.ldexp
local p_math_huge = math.huge
local p_math_pi = math.pi

local M = {}

function M.make(vm)
  local G = {}

  local function pack(...)
    return { n = p_select("#", ...), ... }
  end

  local function is_internal_chunk(c)
    if p_type(c) ~= "string" then return false end
    local n = p_string_len(c)
    if n < 7 then return false end
    return p_string_sub(c, n - 6, n) == "lib.lua" and
      (n == 7 or p_string_sub(c, n - 7, n - 7) == "/")
  end

  local function current_loc()
    local chunk = vm and vm.cur_chunkname
    local line = vm and vm.cur_line
    if p_type(chunk) == "string" and p_type(line) == "number" and line > 0 then
      return chunk, line
    end
    return nil, nil
  end

  local function add_loc(msg)
    if p_type(msg) ~= "string" then return msg end
    local chunk, line = current_loc()
    if chunk ~= nil and not is_internal_chunk(chunk) then
      return chunk .. ":" .. p_tostring(line) .. ": " .. msg
    end
    return msg
  end

  local function raise(msg)
    p_error(msg, 0)
  end

  local function check_table(v, where)
    if p_type(v) ~= "table" then
      raise("bad argument to '" .. (where or "?") .. "' (table expected, got " ..
        p_type(v) .. ")", 0)
    end
  end

  local tostring_b, tonumber_b, pcall_b, xpcall_b, assert_b, error_b
  local pairs_b, ipairs_b, next_b, setmetatable_b, getmetatable_b
  local select_b, rawget_b, rawset_b, rawequal_b, unpack_b, collectgarbage_b

  local string_lib = {}
  local table_lib = {}
  local math_lib = {}
  local table_concat_impl

  -- -----------------------------------------------------------------------
  -- Base library
  -- -----------------------------------------------------------------------
  tostring_b = function(v)
    local t = p_type(v)
    if t == "string" then return v end
    if t == "number" or t == "boolean" or t == "nil" then
      return p_tostring(v)
    end
    if t == "table" then
      local mt = vm:getmeta(v)
      if mt ~= nil then
        local h = p_rawget(mt, "__tostring")
        if h ~= nil then
          local res = vm:call(h, { n = 1, [1] = v })
          local s = res[1]
          if p_type(s) ~= "string" then
            raise("'__tostring' must return a string", 0)
          end
          return s
        end
      end
      return p_tostring(v)
    end
    return p_tostring(v)
  end

  tonumber_b = function(v, base)
    if base == nil then
      return p_tonumber(v)
    end
    if p_type(v) == "number" then return v end
    if p_type(v) ~= "string" then
      raise("bad argument #1 to 'tonumber' (string expected, got " ..
        p_type(v) .. ")", 0)
    end
    base = p_tonumber(base)
    if base == nil or base < 2 or base > 36 then
      raise("bad argument #2 to 'tonumber' (base out of range)", 0)
    end
    local s = v
    local n = p_string_len(s)
    local i = 1
    while i <= n and p_string_byte(s, i) <= 32 do i = i + 1 end
    local neg = false
    if i <= n then
      local c = p_string_byte(s, i)
      if c == 45 then neg = true; i = i + 1
      elseif c == 43 then i = i + 1 end
    end
    local val = 0
    local digits = 0
    while i <= n do
      local c = p_string_byte(s, i)
      local d
      if c >= 48 and c <= 57 then d = c - 48
      elseif c >= 97 and c <= 122 then d = c - 87
      elseif c >= 65 and c <= 90 then d = c - 55
      else break end
      if d >= base then break end
      val = val * base + d
      digits = digits + 1
      i = i + 1
    end
    while i <= n and p_string_byte(s, i) <= 32 do i = i + 1 end
    if digits == 0 or i <= n then return nil end
    if neg then val = -val end
    return val
  end

  error_b = function(msg, level)
    if level == nil then level = 1 end
    if p_type(level) ~= "number" then
      p_error("bad argument #2 to 'error' (number expected, got " ..
        p_type(level) .. ")", 0)
    end
    if level == 1 and p_type(msg) == "string" then
      msg = add_loc(msg)
    end
    p_error(msg, 0)
  end

  assert_b = function(v, ...)
    if not v then
      local msg = p_select(1, ...)
      if msg == nil then msg = "assertion failed!" end
      p_error(add_loc(msg), 0)
    end
    return v, ...
  end

  select_b = function(n, ...)
    return p_select(n, ...)
  end

  rawget_b = function(t, k)
    check_table(t, "rawget")
    return p_rawget(t, k)
  end

  rawset_b = function(t, k, v)
    check_table(t, "rawset")
    p_rawset(t, k, v)
    return t
  end

  rawequal_b = function(a, b)
    return p_rawequal(a, b)
  end

  unpack_b = function(t, i, j)
    check_table(t, "unpack")
    if i == nil then i = 1 end
    return p_unpack(t, i, j)
  end

  setmetatable_b = function(t, mt)
    check_table(t, "setmetatable")
    if mt ~= nil and p_type(mt) ~= "table" then
      raise("bad argument #2 to 'setmetatable' (nil or table expected)", 0)
    end
    local old = vm:getmeta(t)
    if old ~= nil and p_rawget(old, "__metatable") ~= nil then
      raise("cannot change a protected metatable", 0)
    end
    vm:setmeta(t, mt)
    return t
  end

  getmetatable_b = function(v)
    local mt = vm:getmeta(v)
    if mt == nil then return nil end
    local protected = p_rawget(mt, "__metatable")
    if protected ~= nil then return protected end
    return mt
  end

  pcall_b = function(f, ...)
    local args = pack(...)
    local results = nil
    local ok, err = p_pcall(function()
      results = vm:call(f, args)
    end)
    if ok then
      return true, p_unpack(results, 1, results.n)
    end
    return false, err
  end

  xpcall_b = function(f, handler)
    local results = nil
    local ok, err = p_pcall(function()
      results = vm:call(f, { n = 0 })
    end)
    if ok then
      return true, p_unpack(results, 1, results.n)
    end
    local hres = vm:call(handler, { n = 1, [1] = err })
    return false, p_unpack(hres, 1, hres.n)
  end

  next_b = function(t, k)
    check_table(t, "next")
    return p_next(t, k)
  end

  pairs_b = function(t)
    check_table(t, "pairs")
    return next_b, t, nil
  end

  local function ipairs_iter(t, i)
    i = i + 1
    local v = t[i]
    if v ~= nil then return i, v end
    return nil
  end

  ipairs_b = function(t)
    check_table(t, "ipairs")
    return ipairs_iter, t, 0
  end

  local function print_b(...)
    local n = p_select("#", ...)
    local out = {}
    for i = 1, n do
      local v = p_select(i, ...)
      out[i] = tostring_b(v)
    end
    p_print(table_concat_impl(out, "\t"))
  end

  collectgarbage_b = function(opt)
    if p_collectgarbage ~= nil then
      return p_collectgarbage(opt)
    end
    return 0
  end

  -- -----------------------------------------------------------------------
  -- table helpers (needed before table lib is installed)
  -- -----------------------------------------------------------------------
  table_concat_impl = function(t, sep)
    local out = {}
    local n = 0
    local len = #t
    for i = 1, len do
      local v = t[i]
      local tv = p_type(v)
      if tv ~= "string" and tv ~= "number" then
        raise("invalid value (" .. tv .. ") at index " .. p_tostring(i) ..
          " in table for 'concat'", 0)
      end
      n = n + 1
      if tv == "number" then out[n] = p_tostring(v) else out[n] = v end
    end
    local s = sep or ""
    local res = ""
    for i = 1, n do
      if i > 1 then res = res .. s end
      res = res .. out[i]
    end
    return res
  end

  -- -----------------------------------------------------------------------
  -- string library
  -- -----------------------------------------------------------------------
  string_lib.byte = p_string_byte
  string_lib.char = p_string_char
  string_lib.sub = p_string_sub
  string_lib.len = p_string_len
  string_lib.rep = p_string_rep

  local function check_arg_string(v, fname)
    if p_type(v) == "number" then return p_tostring(v) end
    if p_type(v) ~= "string" then
      raise("bad argument #1 to '" .. fname .. "' (string expected, got " ..
        p_type(v) .. ")", 0)
    end
    return v
  end

  local function str_upper(s)
    s = check_arg_string(s, "upper")
    local out = {}
    local n = p_string_len(s)
    for i = 1, n do
      local c = p_string_byte(s, i)
      if c >= 97 and c <= 122 then c = c - 32 end
      out[i] = p_string_char(c)
    end
    return table_concat_impl(out, "")
  end

  local function str_lower(s)
    s = check_arg_string(s, "lower")
    local out = {}
    local n = p_string_len(s)
    for i = 1, n do
      local c = p_string_byte(s, i)
      if c >= 65 and c <= 90 then c = c + 32 end
      out[i] = p_string_char(c)
    end
    return table_concat_impl(out, "")
  end

  local function str_reverse(s)
    s = check_arg_string(s, "reverse")
    local out = {}
    local n = p_string_len(s)
    for i = 1, n do
      out[i] = p_string_char(p_string_byte(s, n - i + 1))
    end
    return table_concat_impl(out, "")
  end

  string_lib.upper = str_upper
  string_lib.lower = str_lower
  string_lib.reverse = str_reverse

  local function plain_find(s, needle, init)
    local slen = p_string_len(s)
    local nlen = p_string_len(needle)
    if init == nil then init = 1 end
    init = p_tonumber(init)
    if init == nil then init = 1 end
    if init < 0 then init = slen + init + 1 end
    if init < 1 then init = 1 end
    if nlen == 0 then
      if init <= slen + 1 then return init, init - 1 end
      return nil
    end
    local last = slen - nlen + 1
    local i = init
    while i <= last do
      local ok = true
      local j = 0
      while j < nlen do
        if p_string_byte(s, i + j) ~= p_string_byte(needle, j + 1) then
          ok = false
          break
        end
        j = j + 1
      end
      if ok then return i, i + nlen - 1 end
      i = i + 1
    end
    return nil
  end

  local PAT_WORK_LIMIT = 60000
  local PAT_DEPTH_LIMIT = 180

  local function pat_class(c, cl)
    local lc = cl
    if lc >= 65 and lc <= 90 then lc = lc + 32 end
    local ok
    if lc == 97 then ok = (c >= 65 and c <= 90) or (c >= 97 and c <= 122)
    elseif lc == 99 then ok = c < 32 or c == 127
    elseif lc == 100 then ok = c >= 48 and c <= 57
    elseif lc == 108 then ok = c >= 97 and c <= 122
    elseif lc == 112 then ok = (c >= 33 and c <= 47) or (c >= 58 and c <= 64) or
      (c >= 91 and c <= 96) or (c >= 123 and c <= 126)
    elseif lc == 115 then ok = c == 32 or (c >= 9 and c <= 13)
    elseif lc == 117 then ok = c >= 65 and c <= 90
    elseif lc == 119 then ok = (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or
      (c >= 48 and c <= 57)
    elseif lc == 120 then ok = (c >= 48 and c <= 57) or (c >= 65 and c <= 70) or
      (c >= 97 and c <= 102)
    elseif lc == 122 then ok = c == 0
    else return c == cl end
    if cl ~= lc then return not ok end
    return ok
  end

  local function bracket_match_char(c, pat, pi)
    local np = p_string_len(pat)
    local j = pi + 1
    local neg = false
    if p_string_byte(pat, j) == 94 then neg = true; j = j + 1 end
    local found = false
    local first = true
    while j <= np do
      local pc = p_string_byte(pat, j)
      if pc == 93 and not first then
        if neg then return not found, j + 1 end
        return found, j + 1
      end
      first = false
      if pc == 37 and j + 1 <= np then
        local cl = p_string_byte(pat, j + 1)
        if pat_class(c, cl) then found = true end
        j = j + 2
      elseif j + 2 <= np and p_string_byte(pat, j + 1) == 45 and
             p_string_byte(pat, j + 2) ~= 93 then
        local hi = p_string_byte(pat, j + 2)
        if c >= pc and c <= hi then found = true end
        j = j + 3
      else
        if c == pc then found = true end
        j = j + 1
      end
    end
    raise("malformed pattern (missing ']')")
  end

  local function item_end(pat, pi)
    local pc = p_string_byte(pat, pi)
    if pc == 37 then
      local cl = p_string_byte(pat, pi + 1)
      if cl == nil then raise("malformed pattern (ends with '%')") end
      if cl == 98 then return pi + 4 end
      if cl == 102 then
        if p_string_byte(pat, pi + 2) ~= 91 then
          raise("missing '[' after '%f' in pattern")
        end
        local _, npi = bracket_match_char(0, pat, pi + 2)
        return npi
      end
      return pi + 2
    end
    if pc == 91 then
      local _, npi = bracket_match_char(0, pat, pi)
      return npi
    end
    return pi + 1
  end

  local function item_single(s, si, pat, pi, caps, ctx)
    ctx.work = ctx.work + 1
    if ctx.work > PAT_WORK_LIMIT then raise("pattern too complex") end
    local sn = p_string_len(s)
    local pc = p_string_byte(pat, pi)
    local c = nil
    if si <= sn then c = p_string_byte(s, si) end
    if pc == 37 then
      local cl = p_string_byte(pat, pi + 1)
      if cl == nil then raise("malformed pattern (ends with '%')") end
      if cl == 98 then
        local x = p_string_byte(pat, pi + 2)
        local y = p_string_byte(pat, pi + 3)
        if x == nil or y == nil then raise("unbalanced pattern") end
        if c ~= x then return nil end
        local depth = 1
        local j = si + 1
        while j <= sn do
          ctx.work = ctx.work + 1
          if ctx.work > PAT_WORK_LIMIT then raise("pattern too complex") end
          local cc = p_string_byte(s, j)
          if cc == y then
            depth = depth - 1
            if depth == 0 then return j + 1, pi + 4 end
          elseif cc == x then
            depth = depth + 1
          end
          j = j + 1
        end
        return nil
      elseif cl == 102 then
        if si > sn + 1 then return nil end
        if p_string_byte(pat, pi + 2) ~= 91 then
          raise("missing '[' after '%f' in pattern")
        end
        local prev = 0
        if si > 1 then prev = p_string_byte(s, si - 1) end
        local cur = 0
        if si <= sn then cur = c end
        local pin, npi = bracket_match_char(prev, pat, pi + 2)
        local cin = bracket_match_char(cur, pat, pi + 2)
        if pin or not cin then return nil end
        return si, npi
      elseif cl >= 49 and cl <= 57 then
        if si > sn then return nil end
        local idx = cl - 48
        if caps == nil or idx > #caps then
          raise("invalid capture index")
        end
        local cap = caps[idx]
        if cap == nil or cap.open or cap.pos ~= nil then
          raise("invalid capture index")
        end
        local len = cap.endpos - cap.start + 1
        if si + len - 1 > sn then return nil end
        local k = 0
        while k < len do
          ctx.work = ctx.work + 1
          if ctx.work > PAT_WORK_LIMIT then raise("pattern too complex") end
          if p_string_byte(s, si + k) ~= p_string_byte(s, cap.start + k) then
            return nil
          end
          k = k + 1
        end
        return si + len, pi + 2
      elseif cl == 48 then
        raise("invalid capture index")
      end
      if si > sn then return nil end
      if pat_class(c, cl) then return si + 1, pi + 2 end
      return nil
    elseif pc == 91 then
      if si > sn then return nil end
      local ok, npi = bracket_match_char(c, pat, pi)
      if ok then return si + 1, npi end
      return nil
    elseif pc == 46 then
      if si > sn then return nil end
      return si + 1, pi + 1
    else
      if si > sn then return nil end
      if c == pc then return si + 1, pi + 1 end
      return nil
    end
  end

  local function clone_caps(caps)
    local out = {}
    for i = 1, #caps do out[i] = caps[i] end
    return out
  end

  local do_match_impl, do_match

  do_match_impl = function(s, si, pat, pi, caps, ctx)
    local sn = p_string_len(s)
    local pn = p_string_len(pat)
    if pi > pn then return si, caps end
    local pc = p_string_byte(pat, pi)
    if pc == 40 then -- '('
      if #caps >= 32 then raise("too many captures") end
      if pi + 1 <= pn and p_string_byte(pat, pi + 1) == 41 then
        local nc = clone_caps(caps)
        nc[#nc + 1] = { pos = si }
        return do_match(s, si, pat, pi + 2, nc, ctx)
      end
      local nc = clone_caps(caps)
      nc[#nc + 1] = { open = true, start = si }
      return do_match(s, si, pat, pi + 1, nc, ctx)
    elseif pc == 41 then -- ')'
      local ci = #caps
      while ci >= 1 and not caps[ci].open do ci = ci - 1 end
      if ci >= 1 then
        local nc = clone_caps(caps)
        nc[ci] = { start = nc[ci].start, endpos = si - 1 }
        return do_match(s, si, pat, pi + 1, nc, ctx)
      end
      -- Unmatched ')' is literal in Lua 5.1 patterns.
    elseif pc == 36 and pi == pn then -- '$'
      if si == sn + 1 then return si, caps end
      return nil
    end
    local iend = item_end(pat, pi)
    local q = p_string_byte(pat, iend)
    if q == 42 or q == 43 or q == 45 or q == 63 then
      local positions = { si }
      local cur = si
      while cur <= sn do
        local nsi = item_single(s, cur, pat, pi, caps, ctx)
        if nsi == nil then break end
        if nsi == cur then break end
        cur = nsi
        if #positions > PAT_WORK_LIMIT then raise("pattern too complex") end
        positions[#positions + 1] = cur
      end
      local max = #positions - 1
      local nextpi = iend + 1
      local min = 0
      if q == 43 then min = 1 end
      if max < min then return nil end
      if q == 45 then
        local cnt = min
        while cnt <= max do
          ctx.work = ctx.work + 1
          if ctx.work > PAT_WORK_LIMIT then raise("pattern too complex") end
          local fs, fc = do_match(s, positions[cnt + 1], pat, nextpi, caps, ctx)
          if fs ~= nil then return fs, fc end
          cnt = cnt + 1
        end
        return nil
      else
        local cnt = max
        if cnt < min then cnt = min end
        while cnt >= min do
          ctx.work = ctx.work + 1
          if ctx.work > PAT_WORK_LIMIT then raise("pattern too complex") end
          local fs, fc = do_match(s, positions[cnt + 1], pat, nextpi, caps, ctx)
          if fs ~= nil then return fs, fc end
          cnt = cnt - 1
        end
        return nil
      end
    else
      local nsi, npi = item_single(s, si, pat, pi, caps, ctx)
      if nsi == nil then return nil end
      return do_match(s, nsi, pat, npi, caps, ctx)
    end
  end

  do_match = function(s, si, pat, pi, caps, ctx)
    ctx.depth = ctx.depth + 1
    if ctx.depth > PAT_DEPTH_LIMIT then raise("pattern too complex") end
    ctx.work = ctx.work + 1
    if ctx.work > PAT_WORK_LIMIT then raise("pattern too complex") end
    local fs, fc = do_match_impl(s, si, pat, pi, caps, ctx)
    ctx.depth = ctx.depth - 1
    return fs, fc
  end

  local function collect_caps(s, caps)
    local out = {}
    local n = 0
    for i = 1, #caps do
      local c = caps[i]
      if c.open then raise("unfinished capture") end
      n = n + 1
      if c.pos ~= nil then
        out[n] = c.pos
      else
        out[n] = p_string_sub(s, c.start, c.endpos)
      end
    end
    return out, n
  end

  local function find_pattern(s, pat, init, plain, ctx, literal_anchor)
    local sn = p_string_len(s)
    if init == nil then init = 1 end
    init = p_tonumber(init)
    if init == nil then init = 1 end
    if init < 0 then init = sn + init + 1 end
    if init < 1 then init = 1 end
    if init > sn + 1 then return nil end
    if plain then
      local a, b = plain_find(s, pat, init)
      if a == nil then return nil end
      return a, b, {}, 0
    end
    if ctx == nil then ctx = { work = 0, depth = 0 } end
    local anchor = false
    local pstart = 1
    if not literal_anchor and p_string_byte(pat, 1) == 94 then
      anchor = true
      pstart = 2
    end
    local si = init
    while si <= sn + 1 do
      ctx.work = ctx.work + 1
      if ctx.work > PAT_WORK_LIMIT then raise("pattern too complex") end
      local fs, fc = do_match(s, si, pat, pstart, {}, ctx)
      if fs ~= nil then
        local caps, nc = collect_caps(s, fc)
        return si, fs - 1, caps, nc
      end
      if anchor then break end
      si = si + 1
    end
    return nil
  end

  string_lib.find = function(s, pat, init, plain)
    s = check_arg_string(s, "find")
    pat = check_arg_string(pat, "find")
    local start, last, caps, nc = find_pattern(s, pat, init, plain)
    if start == nil then return nil end
    if nc == 0 then return start, last end
    return start, last, p_unpack(caps, 1, nc)
  end

  string_lib.match = function(s, pat, init)
    s = check_arg_string(s, "match")
    pat = check_arg_string(pat, "match")
    local start, last, caps, nc = find_pattern(s, pat, init, false)
    if start == nil then return nil end
    if nc == 0 then return p_string_sub(s, start, last) end
    return p_unpack(caps, 1, nc)
  end

  string_lib.gmatch = function(s, pat)
    s = check_arg_string(s, "gmatch")
    pat = check_arg_string(pat, "gmatch")
    local pos = 1
    local sn = p_string_len(s)
    local ctx = { work = 0, depth = 0 }
    return function()
      while pos <= sn + 1 do
        local start, last, caps, nc = find_pattern(s, pat, pos, false, ctx, true)
        if start == nil then return nil end
        if last < start then
          pos = start + 1
        else
          pos = last + 1
        end
        if nc == 0 then return p_string_sub(s, start, last) end
        return p_unpack(caps, 1, nc)
      end
      return nil
    end
  end

  local function expand_replacement(repl, whole, caps, nc)
    local out = {}
    local n = 0
    local rn = p_string_len(repl)
    local i = 1
    while i <= rn do
      local c = p_string_byte(repl, i)
      if c == 37 then
        if i == rn then
          n = n + 1; out[n] = p_string_char(0); i = i + 1
        else
          local d = p_string_byte(repl, i + 1)
          if d == 37 then n = n + 1; out[n] = "%"; i = i + 2
          elseif d == 48 then n = n + 1; out[n] = whole; i = i + 2
          elseif d >= 49 and d <= 57 then
            local idx = d - 48
            if idx > nc then raise("invalid capture index") end
            local v = caps[idx]
            if p_type(v) == "number" then
              raise("invalid capture index")
            end
            n = n + 1
            out[n] = v
            i = i + 2
          else
            n = n + 1; out[n] = p_string_char(d); i = i + 2
          end
        end
      else
        n = n + 1
        out[n] = p_string_char(c)
        i = i + 1
      end
    end
    return table_concat_impl(out, "")
  end

  string_lib.gsub = function(s, pat, repl, maxn)
    s = check_arg_string(s, "gsub")
    pat = check_arg_string(pat, "gsub")
    local rt = p_type(repl)
    if rt ~= "string" and rt ~= "number" and rt ~= "function" and
       rt ~= "table" then
      raise("bad argument #3 to 'gsub' (string/function/table expected)")
    end
    local sn = p_string_len(s)
    local anchor = (p_string_byte(pat, 1) == 94)
    local pos = 1
    local out = {}
    local on = 0
    local count = 0
    local limit = nil
    if maxn ~= nil then
      if p_type(maxn) ~= "number" then
        raise("bad argument #4 to 'gsub' (number expected, got " ..
          p_type(maxn) .. ")")
      end
      limit = maxn
    end
    local ctx = { work = 0, depth = 0 }
    while pos <= sn + 1 do
      if limit ~= nil and count >= limit then break end
      local start, last, caps, nc = find_pattern(s, pat, pos, false, ctx)
      if start == nil then break end
      on = on + 1
      out[on] = p_string_sub(s, pos, start - 1)
      local whole = p_string_sub(s, start, last)
      local replstr
      if rt == "function" then
        local a = { n = 0 }
        if nc == 0 then
          a.n = 1
          a[1] = whole
        else
          a.n = nc
          for i = 1, nc do a[i] = caps[i] end
        end
        local res = vm:call(repl, a)
        local rv = res[1]
        if rv == nil or rv == false then replstr = whole
        elseif p_type(rv) == "string" or p_type(rv) == "number" then
          replstr = tostring_b(rv)
        else
          raise("invalid replacement value (a " .. p_type(rv) .. ")")
        end
      elseif rt == "table" then
        local key
        if nc == 0 then key = whole else key = caps[1] end
        local rv = vm:gettable(repl, key)
        if rv == nil or rv == false then replstr = whole
        elseif p_type(rv) == "string" or p_type(rv) == "number" then
          replstr = tostring_b(rv)
        else
          raise("invalid replacement value (a " .. p_type(rv) .. ")")
        end
      else
        replstr = expand_replacement(tostring_b(repl), whole, caps, nc)
      end
      on = on + 1
      out[on] = replstr
      count = count + 1
      if last < start then
        if start <= sn then
          on = on + 1
          out[on] = p_string_sub(s, start, start)
        end
        pos = start + 1
      else
        pos = last + 1
      end
      if anchor then break end
    end
    if pos <= sn then
      on = on + 1
      out[on] = p_string_sub(s, pos, sn)
    end
    return table_concat_impl(out, ""), count
  end

  -- string.format: validated host-compatible formatting. The enclosing
  -- runtime's native formatter supplies exact C printf conversions (including
  -- 64-bit integer wraps, %q escaping, %e/%g/%f and NaN/Inf/-0). Unsupported
  -- or malformed directives are rejected explicitly with guest errors.
  local function validate_format(fmt)
    local fn = p_string_len(fmt)
    local i = 1
    while i <= fn do
      if p_string_byte(fmt, i) == 37 then
        local start = i
        i = i + 1
        if i > fn then
          raise("invalid option '%' to 'format'")
        end
        if p_string_byte(fmt, i) == 37 then
          i = i + 1
        else
          while i <= fn do
            local fc = p_string_byte(fmt, i)
            if fc == 45 or fc == 43 or fc == 32 or fc == 35 or fc == 48 then
              i = i + 1
            else break end
          end
          while i <= fn do
            local fc = p_string_byte(fmt, i)
            if fc >= 48 and fc <= 57 then i = i + 1 else break end
          end
          if i <= fn and p_string_byte(fmt, i) == 46 then
            i = i + 1
            while i <= fn do
              local fc = p_string_byte(fmt, i)
              if fc >= 48 and fc <= 57 then i = i + 1 else break end
            end
          end
          if i > fn then
            raise("invalid option '" ..
              p_string_sub(fmt, start, fn) .. "' to 'format'")
          end
          local dir = p_string_byte(fmt, i)
          local ok = dir == 100 or dir == 105 or dir == 117 or dir == 111 or
            dir == 120 or dir == 88 or dir == 99 or dir == 115 or dir == 113 or
            dir == 101 or dir == 69 or dir == 102 or dir == 103 or dir == 71
          if not ok then
            raise("invalid option '%" .. p_string_char(dir) ..
              "' to 'format'")
          end
          i = i + 1
        end
      else
        i = i + 1
      end
    end
  end

  string_lib.format = function(fmt, ...)
    fmt = check_arg_string(fmt, "format")
    validate_format(fmt)
    local res = pack(p_pcall(p_string_format, fmt, ...))
    if res[1] then
      return res[2]
    end
    local msg = res[2]
    if p_type(msg) ~= "string" then p_error(msg, 0) end
    -- Strip any host source prefix before adding the guest call location.
    local chunk = current_loc()
    if chunk ~= nil then
      local colon = nil
      for i = 1, p_string_len(msg) do
        if p_string_byte(msg, i) == 58 and colon == nil then colon = i end
      end
      if colon ~= nil and colon <= 80 and
         p_string_byte(msg, colon) ~= 32 then
        local maybe = p_string_sub(msg, 1, colon - 1)
        if p_type(maybe) == "string" and
           (p_string_sub(maybe, 1, 1) == "/" or
            p_string_sub(maybe, 1, 1) == ".") then
          msg = p_string_sub(msg, colon + 1)
        end
      end
    end
    raise(msg)
  end

  -- -----------------------------------------------------------------------
  -- table library
  -- -----------------------------------------------------------------------
  table_lib.concat = function(t, sep, i, j)
    check_table(t, "concat")
    if i == nil then i = 1 end
    if j == nil then j = #t end
    if sep == nil then sep = "" end
    sep = check_arg_string(sep, "concat")
    local out = {}
    local n = 0
    for k = i, j do
      local v = t[k]
      local tv = p_type(v)
      if tv ~= "string" and tv ~= "number" then
        raise("invalid value (" .. tv .. ") at index " .. p_tostring(k) ..
          " in table for 'concat'", 0)
      end
      n = n + 1
      if tv == "number" then out[n] = p_tostring(v) else out[n] = v end
    end
    return table_concat_impl(out, sep)
  end

  table_lib.insert = function(t, a, b)
    check_table(t, "insert")
    local n = #t
    if b == nil then
      t[n + 1] = a
    else
      if p_type(a) ~= "number" then
        raise("bad argument #2 to 'insert' (number expected, got " ..
          p_type(a) .. ")")
      end
      local pos = p_math_floor(a)
      for i = n, pos, -1 do
        t[i + 1] = t[i]
      end
      t[pos] = b
    end
  end

  table_lib.remove = function(t, pos)
    check_table(t, "remove")
    local n = #t
    if pos == nil then pos = n end
    if p_type(pos) ~= "number" then
      raise("bad argument #2 to 'remove' (number expected, got " ..
        p_type(pos) .. ")")
    end
    pos = p_math_floor(pos)
    if n == 0 or pos ~= pos or pos < 1 or pos > n then
      return nil
    end
    local v = t[pos]
    for i = pos, n - 1 do
      t[i] = t[i + 1]
    end
    t[n] = nil
    return v
  end

  local function sort_less(a, b, comp)
    if comp ~= nil then
      local r = vm:call(comp, { n = 2, [1] = a, [2] = b })
      local v = r[1]
      return v ~= nil and v ~= false
    end
    return a < b
  end

  local function sort_swap(a, i, j)
    local tmp = a[i]
    a[i] = a[j]
    a[j] = tmp
  end

  local function sort_part(a, l, u, comp)
    while l < u do
      if sort_less(a[u], a[l], comp) then sort_swap(a, l, u) end
      if u - l == 1 then break end
      local i = p_math_floor((l + u) / 2)
      if sort_less(a[i], a[l], comp) then
        sort_swap(a, i, l)
      else
        if sort_less(a[u], a[i], comp) then sort_swap(a, i, u) end
      end
      if u - l == 2 then break end
      sort_swap(a, i, u - 1)
      i = l
      local j = u - 1
      while true do
        i = i + 1
        while i <= u do
          if not sort_less(a[i], a[u - 1], comp) then break end
          i = i + 1
          if i > u then raise("invalid order function for sorting") end
        end
        j = j - 1
        while j >= l do
          if not sort_less(a[u - 1], a[j], comp) then break end
          j = j - 1
          if j < l then raise("invalid order function for sorting") end
        end
        if j < i then break end
        sort_swap(a, i, j)
      end
      sort_swap(a, u - 1, i)
      local jj, ii
      if i - l < u - i then
        jj = l
        ii = i - 1
        l = ii + 2
      else
        jj = i + 1
        ii = u
        u = jj - 2
      end
      sort_part(a, jj, ii, comp)
    end
  end

  table_lib.sort = function(t, comp)
    check_table(t, "sort")
    if comp ~= nil and p_type(comp) ~= "function" then
      raise("bad argument #2 to 'sort' (function expected, got " ..
        p_type(comp) .. ")")
    end
    local n = #t
    if n > 1 then sort_part(t, 1, n, comp) end
  end

  table_lib.maxn = function(t)
    check_table(t, "maxn")
    local max = 0
    local k = p_next(t)
    while k ~= nil do
      if p_type(k) == "number" and k > max then max = k end
      k = p_next(t, k)
    end
    return max
  end

  -- -----------------------------------------------------------------------
  -- math library
  -- -----------------------------------------------------------------------
  math_lib.floor = p_math_floor
  math_lib.ceil = p_math_ceil
  math_lib.abs = p_math_abs
  math_lib.sqrt = p_math_sqrt
  math_lib.sin = p_math_sin
  math_lib.cos = p_math_cos
  math_lib.tan = p_math_tan
  math_lib.asin = p_math_asin
  math_lib.acos = p_math_acos
  math_lib.atan = p_math_atan
  math_lib.atan2 = p_math_atan2
  math_lib.exp = p_math_exp
  math_lib.log = p_math_log
  math_lib.log10 = p_math_log10
  math_lib.pow = p_math_pow
  math_lib.fmod = p_math_fmod
  math_lib.mod = p_math_fmod
  math_lib.modf = p_math_modf
  math_lib.frexp = p_math_frexp
  math_lib.ldexp = p_math_ldexp
  math_lib.huge = p_math_huge
  math_lib.pi = p_math_pi

  local function math_minmax(name, is_max)
    local fn = function(...)
      local n = p_select("#", ...)
      if n == 0 then raise("bad argument #1 to '" .. name .. "' (number expected, got no value)", 0) end
      local best = p_select(1, ...)
      if p_type(best) ~= "number" then
        raise("bad argument #1 to '" .. name .. "' (number expected, got " .. p_type(best) .. ")", 0)
      end
      for i = 2, n do
        local v = p_select(i, ...)
        if p_type(v) ~= "number" then
          raise("bad argument #" .. p_tostring(i) .. " to '" .. name ..
            "' (number expected, got " .. p_type(v) .. ")", 0)
        end
        if (is_max and v > best) or ((not is_max) and v < best) then best = v end
      end
      return best
    end
    return fn
  end

  math_lib.min = math_minmax("min", false)
  math_lib.max = math_minmax("max", true)

  local rng_state = 1
  math_lib.randomseed = function(seed)
    rng_state = p_math_floor(p_tonumber(seed) or 1) % 2147483647
    if rng_state == 0 then rng_state = 1 end
  end
  math_lib.random = function(a, b)
    rng_state = (rng_state * 1103515245 + 12345) % 2147483648
    local r = rng_state / 2147483648
    if a == nil then return r end
    a = p_math_floor(p_tonumber(a) or 1)
    if b == nil then
      if a < 1 then raise("bad argument #1 to 'random' (interval is empty)", 0) end
      return p_math_floor(r * a) + 1
    end
    b = p_math_floor(p_tonumber(b) or a)
    if b < a then raise("bad argument #2 to 'random' (interval is empty)", 0) end
    return p_math_floor(r * (b - a + 1)) + a
  end

  -- -----------------------------------------------------------------------
  -- Wire globals
  -- -----------------------------------------------------------------------
  G._G = G
  G._VERSION = "Lua 5.1"
  G.type = p_type
  G.tostring = tostring_b
  G.tonumber = tonumber_b
  G.error = error_b
  G.assert = assert_b
  G.select = select_b
  G.rawget = rawget_b
  G.rawset = rawset_b
  G.rawequal = rawequal_b
  G.unpack = unpack_b
  G.setmetatable = setmetatable_b
  G.getmetatable = getmetatable_b
  G.pcall = pcall_b
  G.xpcall = xpcall_b
  G.next = next_b
  G.pairs = pairs_b
  G.ipairs = ipairs_b
  G.print = print_b
  G.collectgarbage = collectgarbage_b
  G.string = string_lib
  G.table = table_lib
  G.math = math_lib

  return G
end

return M
