-- v3/selfhost/lib.lua
-- Self-hosted standard library subset implemented in Lua (pure Lua 5.1).
-- Only a small bootstrap floor is captured from the enclosing runtime:
--   type, tostring, tonumber, error, select, unpack, pcall, print,
--   next, rawget, rawset, rawequal, collectgarbage,
--   string.byte/char/sub/len/rep,
--   math.floor/ceil/abs/sqrt/sin/cos/tan/asin/acos/atan/atan2/exp/log/log10/
--        pow/fmod/modf/frexp/ldexp/huge/pi
-- Everything else (base wrappers, tostring metamethod, tonumber with base,
-- pcall/xpcall/assert/error, pairs/ipairs, string patterns/format/case,
-- table.*, math.min/max/random, metatable protection) is Lua code below.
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

  local function check_table(v, where)
    if p_type(v) ~= "table" then
      p_error("bad argument to '" .. (where or "?") .. "' (table expected, got " ..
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
            p_error("'__tostring' must return a string", 0)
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
      p_error("bad argument #1 to 'tonumber' (string expected, got " ..
        p_type(v) .. ")", 0)
    end
    base = p_tonumber(base)
    if base == nil or base < 2 or base > 36 then
      p_error("bad argument #2 to 'tonumber' (base out of range)", 0)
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
    -- Source position formatting is a host/compiler concern; keep message
    -- objects intact (stable under pcall and differential testing).
    p_error(msg, 0)
  end

  assert_b = function(v, ...)
    if not v then
      local msg = p_select(1, ...)
      if msg == nil then msg = "assertion failed!" end
      p_error(msg, 0)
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
      p_error("bad argument #2 to 'setmetatable' (nil or table expected)", 0)
    end
    local old = vm:getmeta(t)
    if old ~= nil and p_rawget(old, "__metatable") ~= nil then
      p_error("cannot change a protected metatable", 0)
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
        p_error("invalid value (" .. tv .. ") at index " .. p_tostring(i) ..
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
      p_error("bad argument #1 to '" .. fname .. "' (string expected, got " ..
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

  local function bracket_match(s, si, pat, pi)
    local np = p_string_len(pat)
    local j = pi + 1
    local neg = false
    if p_string_byte(pat, j) == 94 then neg = true; j = j + 1 end
    local c = p_string_byte(s, si)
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
    p_error("malformed pattern (missing ']')", 0)
  end

  local function item_end(pat, pi)
    local pc = p_string_byte(pat, pi)
    if pc == 37 then return pi + 2 end
    if pc == 91 then
      local np = p_string_len(pat)
      local j = pi + 1
      if p_string_byte(pat, j) == 94 then j = j + 1 end
      if p_string_byte(pat, j) == 93 then j = j + 1 end
      while j <= np do
        local b = p_string_byte(pat, j)
        if b == 37 then j = j + 2
        elseif b == 93 then return j + 1
        else j = j + 1 end
      end
      p_error("malformed pattern (missing ']')", 0)
    end
    return pi + 1
  end

  local function item_single(s, si, pat, pi)
    local sn = p_string_len(s)
    if si > sn then return nil end
    local pc = p_string_byte(pat, pi)
    local c = p_string_byte(s, si)
    if pc == 37 then
      local cl = p_string_byte(pat, pi + 1)
      if cl == nil then p_error("malformed pattern (ends with '%')", 0) end
      if pat_class(c, cl) then return si + 1, pi + 2 end
      return nil
    elseif pc == 91 then
      local ok, npi = bracket_match(s, si, pat, pi)
      if ok then return si + 1, npi end
      return nil
    elseif pc == 46 then
      return si + 1, pi + 1
    else
      if c == pc then return si + 1, pi + 1 end
      return nil
    end
  end

  local function clone_caps(caps)
    local out = {}
    for i = 1, #caps do out[i] = caps[i] end
    return out
  end

  local do_match

  do_match = function(s, si, pat, pi, caps)
    local sn = p_string_len(s)
    local pn = p_string_len(pat)
    if pi > pn then return si, caps end
    local pc = p_string_byte(pat, pi)
    if pc == 40 then -- '('
      if pi + 1 <= pn and p_string_byte(pat, pi + 1) == 41 then
        local nc = clone_caps(caps)
        nc[#nc + 1] = { pos = si }
        return do_match(s, si, pat, pi + 2, nc)
      end
      local nc = clone_caps(caps)
      nc[#nc + 1] = { open = true, start = si }
      return do_match(s, si, pat, pi + 1, nc)
    elseif pc == 41 then -- ')'
      local ci = #caps
      while ci >= 1 and not caps[ci].open do ci = ci - 1 end
      if ci < 1 then p_error("invalid pattern capture", 0) end
      local nc = clone_caps(caps)
      nc[ci] = { start = nc[ci].start, endpos = si - 1 }
      return do_match(s, si, pat, pi + 1, nc)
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
        local nsi = item_single(s, cur, pat, pi)
        if nsi == nil then break end
        cur = nsi
        positions[#positions + 1] = cur
      end
      local max = #positions - 1
      local nextpi = iend + 1
      local min = 0
      if q == 43 then min = 1 end
      if q == 45 then
        local cnt = min
        while cnt <= max do
          local fs, fc = do_match(s, positions[cnt + 1], pat, nextpi, caps)
          if fs ~= nil then return fs, fc end
          cnt = cnt + 1
        end
        return nil
      else
        local cnt = max
        if cnt < min then cnt = min end
        while cnt >= min do
          local fs, fc = do_match(s, positions[cnt + 1], pat, nextpi, caps)
          if fs ~= nil then return fs, fc end
          cnt = cnt - 1
        end
        return nil
      end
    else
      local nsi, npi = item_single(s, si, pat, pi)
      if nsi == nil then return nil end
      return do_match(s, nsi, pat, npi, caps)
    end
  end

  local function collect_caps(s, caps)
    local out = {}
    local n = 0
    for i = 1, #caps do
      local c = caps[i]
      if c.open then p_error("unfinished capture", 0) end
      n = n + 1
      if c.pos ~= nil then
        out[n] = c.pos
      else
        out[n] = p_string_sub(s, c.start, c.endpos)
      end
    end
    return out, n
  end

  local function find_pattern(s, pat, init, plain)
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
    local anchor = false
    local pstart = 1
    if p_string_byte(pat, 1) == 94 then
      anchor = true
      pstart = 2
    end
    if anchor and init > 1 then return nil end
    local si = init
    while si <= sn + 1 do
      local fs, fc = do_match(s, si, pat, pstart, {})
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
    return function()
      while pos <= sn + 1 do
        local start, last, caps, nc = find_pattern(s, pat, pos, false)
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
        local d = p_string_byte(repl, i + 1)
        if d == 37 then n = n + 1; out[n] = "%"; i = i + 2
        elseif d == 48 then n = n + 1; out[n] = whole; i = i + 2
        elseif d ~= nil and d >= 49 and d <= 57 then
          local idx = d - 48
          if idx > nc then p_error("invalid capture index", 0) end
          local v = caps[idx]
          if p_type(v) == "number" then
            p_error("invalid capture index", 0)
          end
          n = n + 1
          out[n] = v
          i = i + 2
        else
          n = n + 1; out[n] = "%"; i = i + 1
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
    local sn = p_string_len(s)
    local anchor = (p_string_byte(pat, 1) == 94)
    local pos = 1
    local out = {}
    local on = 0
    local count = 0
    local limit = nil
    if maxn ~= nil then limit = p_tonumber(maxn) end
    while pos <= sn + 1 do
      if limit ~= nil and count >= limit then break end
      local start, last, caps, nc = find_pattern(s, pat, pos, false)
      if start == nil then break end
      on = on + 1
      out[on] = p_string_sub(s, pos, start - 1)
      local whole = p_string_sub(s, start, last)
      local replstr
      local rt = p_type(repl)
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
        else replstr = tostring_b(rv) end
      elseif rt == "table" then
        local key
        if nc == 0 then key = whole else key = caps[1] end
        local rv = repl[key]
        if rv == nil or rv == false then replstr = whole
        else replstr = tostring_b(rv) end
      else
        repl = check_arg_string(repl, "gsub")
        replstr = expand_replacement(repl, whole, caps, nc)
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

  -- string.format subset (%%, %s, %d/%i, %u, %o, %x/%X, %c, %f, %q)
  local function fmt_pad(s, width, left, zero)
    local pad = width - p_string_len(s)
    if pad <= 0 then return s end
    local fill = " "
    if zero and not left then fill = "0" end
    local p = p_string_rep(fill, pad)
    if left then return s .. p end
    if zero and p_string_byte(s, 1) == 45 then
      return "-" .. p .. p_string_sub(s, 2)
    end
    return p .. s
  end

  local function fmt_fixed(x, prec)
    if prec == nil or prec < 0 then prec = 6 end
    local neg = x < 0
    if neg then x = -x end
    local scale = 1
    for i = 1, prec do scale = scale * 10 end
    local rounded = p_math_floor(x * scale + 0.5)
    local ip = p_math_floor(rounded / scale)
    local fp = rounded - ip * scale
    local fs = p_tostring(fp)
    if prec > 0 then
      while p_string_len(fs) < prec do fs = "0" .. fs end
    else
      fs = ""
    end
    local s = p_tostring(ip)
    if prec > 0 then s = s .. "." .. fs end
    if neg and (ip ~= 0 or fp ~= 0) then s = "-" .. s end
    return s
  end

  local function fmt_int(x)
    if x ~= x then return "nan" end
    if x == p_math_huge then return "inf" end
    if x == -p_math_huge then return "-inf" end
    return p_tostring(p_math_floor(x))
  end

  local function fmt_base(x, base, upper)
    if x < 0 then return "-" .. fmt_base(-x, base, upper) end
    x = p_math_floor(x)
    if x == 0 then return "0" end
    local digits = "0123456789abcdef"
    if upper then digits = "0123456789ABCDEF" end
    local out = {}
    local n = 0
    while x > 0 do
      local d = x % base
      n = n + 1
      out[n] = p_string_sub(digits, d + 1, d + 1)
      x = p_math_floor(x / base)
    end
    local rev = {}
    for i = n, 1, -1 do rev[#rev + 1] = out[i] end
    return table_concat_impl(rev, "")
  end

  local function fmt_quote(s)
    local out = {}
    local n = 0
    local len = p_string_len(s)
    n = n + 1; out[n] = "\""
    for i = 1, len do
      local c = p_string_byte(s, i)
      if c == 34 then n = n + 1; out[n] = "\\\""
      elseif c == 92 then n = n + 1; out[n] = "\\\\"
      elseif c == 10 then n = n + 1; out[n] = "\\n"
      elseif c == 13 then n = n + 1; out[n] = "\\r"
      elseif c == 9 then n = n + 1; out[n] = "\\t"
      elseif c < 32 or c > 126 then
        local ds = fmt_base(c, 10, false)
        while p_string_len(ds) < 3 do ds = "0" .. ds end
        n = n + 1; out[n] = "\\" .. ds
      else n = n + 1; out[n] = p_string_char(c) end
    end
    n = n + 1; out[n] = "\""
    return table_concat_impl(out, "")
  end

  string_lib.format = function(fmt, ...)
    fmt = check_arg_string(fmt, "format")
    local fn = p_string_len(fmt)
    local ai = 0
    local out = {}
    local on = 0
    local i = 1
    while i <= fn do
      local c = p_string_byte(fmt, i)
      if c ~= 37 then
        on = on + 1; out[on] = p_string_sub(fmt, i, i)
        i = i + 1
      else
        i = i + 1
        if i > fn then p_error("invalid option '%' to 'format'", 0) end
        local d = p_string_byte(fmt, i)
        if d == 37 then
          on = on + 1; out[on] = "%"
          i = i + 1
        else
          local left = false
          local zero = false
          while i <= fn do
            local fc = p_string_byte(fmt, i)
            if fc == 45 then left = true; i = i + 1
            elseif fc == 48 then zero = true; i = i + 1
            elseif fc == 43 or fc == 32 or fc == 35 then i = i + 1
            else break end
          end
          local width = 0
          while i <= fn do
            local fc = p_string_byte(fmt, i)
            if fc >= 48 and fc <= 57 then
              width = width * 10 + (fc - 48); i = i + 1
            else break end
          end
          local prec = nil
          if i <= fn and p_string_byte(fmt, i) == 46 then
            i = i + 1
            prec = 0
            while i <= fn do
              local fc = p_string_byte(fmt, i)
              if fc >= 48 and fc <= 57 then
                prec = prec * 10 + (fc - 48); i = i + 1
              else break end
            end
          end
          if i > fn then p_error("invalid format", 0) end
          local dir = p_string_byte(fmt, i)
          i = i + 1
          ai = ai + 1
          local v = p_select(ai, ...)
          local sval
          if dir == 115 then
            sval = tostring_b(v)
            if prec ~= nil and prec < p_string_len(sval) then
              sval = p_string_sub(sval, 1, prec)
            end
          elseif dir == 100 or dir == 105 then
            sval = fmt_int(tonumber_b(v) or 0)
          elseif dir == 117 then
            local nv = tonumber_b(v) or 0
            if nv < 0 then nv = nv + 4294967296 end
            sval = fmt_int(nv)
          elseif dir == 120 then
            sval = fmt_base(tonumber_b(v) or 0, 16, false)
          elseif dir == 88 then
            sval = fmt_base(tonumber_b(v) or 0, 16, true)
          elseif dir == 111 then
            sval = fmt_base(tonumber_b(v) or 0, 8, false)
          elseif dir == 99 then
            sval = p_string_char((tonumber_b(v) or 0) % 256)
          elseif dir == 102 then
            sval = fmt_fixed(tonumber_b(v) or 0, prec)
          elseif dir == 101 or dir == 69 or dir == 103 or dir == 71 then
            sval = p_tostring(tonumber_b(v) or 0)
          elseif dir == 113 then
            sval = fmt_quote(tostring_b(v))
          else
            p_error("invalid option '%" .. p_string_char(dir) .. "' to 'format'", 0)
          end
          sval = fmt_pad(sval, width, left, zero)
          on = on + 1
          out[on] = sval
        end
      end
    end
    return table_concat_impl(out, "")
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
        p_error("invalid value (" .. tv .. ") at index " .. p_tostring(k) ..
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
    pos = p_math_floor(pos)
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

  local function sort_part(a, lo, hi, comp)
    if lo >= hi then return end
    local mid = p_math_floor((lo + hi) / 2)
    local pivot = a[mid]
    local i = lo
    local j = hi
    while i <= j do
      while i <= j and sort_less(a[i], pivot, comp) do i = i + 1 end
      while i <= j and sort_less(pivot, a[j], comp) do j = j - 1 end
      if i <= j then
        local tmp = a[i]
        a[i] = a[j]
        a[j] = tmp
        i = i + 1
        j = j - 1
      end
    end
    if lo < j then sort_part(a, lo, j, comp) end
    if i < hi then sort_part(a, i, hi, comp) end
  end

  table_lib.sort = function(t, comp)
    check_table(t, "sort")
    sort_part(t, 1, #t, comp)
  end

  table_lib.maxn = function(t)
    check_table(t, "maxn")
    local max = 0
    local k = p_next(t)
    while k ~= nil do
      local nk = p_tonumber(k)
      if nk ~= nil and nk > max then max = nk end
      k = p_next(t, k)
    end
    return p_math_floor(max)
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
      if n == 0 then p_error("bad argument #1 to '" .. name .. "' (number expected, got no value)", 0) end
      local best = p_select(1, ...)
      if p_type(best) ~= "number" then
        p_error("bad argument #1 to '" .. name .. "' (number expected, got " .. p_type(best) .. ")", 0)
      end
      for i = 2, n do
        local v = p_select(i, ...)
        if p_type(v) ~= "number" then
          p_error("bad argument #" .. p_tostring(i) .. " to '" .. name ..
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
      if a < 1 then p_error("bad argument #1 to 'random' (interval is empty)", 0) end
      return p_math_floor(r * a) + 1
    end
    b = p_math_floor(p_tonumber(b) or a)
    if b < a then p_error("bad argument #2 to 'random' (interval is empty)", 0) end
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
