-- v3/selfhost/vm.lua
-- Executable SSA IR interpreter written in pure Lua 5.1.
--
-- Design highlights:
--  * Values live in a per-call array indexed by static SSA value id. Constants
--    occupy ids 1..proto.nconst and resolve directly from the shared immutable
--    proto.consts table through a per-proto __index metatable (never copied
--    into each frame); non-constant values occupy their own slots > nconst.
--  * PHIs at block entry are executed as parallel copies: all incoming values
--    are read into a reusable temporary array before any phi destination is
--    written (required for swap cycles across loop backedges). Per-block
--    predecessor->arg source/destination index plans are cached lazily on the
--    VM (derived from IR, never serialized) so block entries avoid scanning
--    phi.args.
--  * Guest closures are host function objects tagged in a weak-keyed (or
--    out-of-band if the host itself is this VM) table, so type()/identity work.
--  * Guest tables are ordinary host tables. Guest metatables are kept in an
--    out-of-band map so layered self-hosting never collides with host metas.
--  * Captured locals are heap cells ({v=...}); closures capture cell objects.
--  * Calls between VM closures use an explicit frame stack (no host recursion
--    for guest->guest calls); proper TAILCALL terminators reuse the current
--    frame without growing max_frames. Host re-entry (pcall/xpcall, metamethod
--    dispatch, host callbacks) increments a VM-level host_depth counter guarded
--    by max_reentry and restores it across errors via pcall+rethrow. Runtime
--    errors unwind guest frames; pcall catches them outside run_closure.
--
-- Load-time bootstrap primitives (resolved from the enclosing runtime's
-- globals, so the same source runs on host LuaJIT and inside another copy of
-- this VM):
--   type, tostring, tonumber, error, select, unpack, setmetatable,
--   rawget, rawset, next, pcall, string.sub

local type = type
local tostring = tostring
local tonumber = tonumber
local error = error
local select = select
local unpack = unpack
local setmetatable = setmetatable
local rawget = rawget
local rawset = rawset
local pcall = pcall
local string_sub = string.sub
local math_floor = math.floor
local math_frexp = math.frexp

local M = {}

local function pack(...)
  return { n = select("#", ...), ... }
end

local EMPTY_TUPLE = { n = 0 }

local function is_internal_chunk(c)
  if type(c) ~= "string" then return false end
  local n = #c
  if n >= 6 and string_sub(c, n - 5, n) == "vm.lua" and
     (n == 6 or string_sub(c, n - 6, n - 6) == "/") then
    return true
  end
  if n >= 7 and string_sub(c, n - 6, n) == "lib.lua" and
     (n == 7 or string_sub(c, n - 7, n - 7) == "/") then
    return true
  end
  return false
end

local function rt_error(self, msg)
  local line = self and self.cur_line or 0
  local chunk = self and self.cur_chunkname
  if chunk ~= nil and line ~= nil and line > 0 and
     not is_internal_chunk(chunk) then
    error(tostring(chunk) .. ":" .. tostring(line) .. ": " .. msg, 0)
  end
  error(msg, 0)
end

local function host_call_packed(fn, args)
  return pack(fn(unpack(args, 1, args.n or 0)))
end

-- Protected guest->host call boundary: count host re-entry depth and restore
-- it even when the host function raises. Lua 5.1 has no finally, so the raw
-- call is wrapped in pcall and any error object is rethrown unchanged.
local function call_host_function(self, fn, args)
  local depth = (self.host_depth or 0) + 1
  local limit = self.max_reentry or 256
  if depth > limit then
    rt_error(self, "stack overflow")
  end
  self.host_depth = depth
  local ok, res = pcall(host_call_packed, fn, args)
  self.host_depth = depth - 1
  if not ok then
    error(res, 0)
  end
  return res
end

local function build_plans(proto)
  local plans = {}
  local blocks = proto.blocks
  for bi = 1, #blocks do
    local b = blocks[bi]
    if type(b) == "table" and type(b.phis) == "table" then
      local phis = b.phis
      local n = #phis
      if n > 0 then
        local dsts = {}
        local by = {}
        for i = 1, n do
          local phi = phis[i]
          dsts[i] = phi.dst
          local args = phi.args
          for j = 1, #args do
            local a = args[j]
            local pred = a.pred
            local srcs = by[pred]
            if srcs == nil then
              srcs = {}
              by[pred] = srcs
            end
            srcs[i] = a.val
          end
        end
        plans[bi] = { n = n, dsts = dsts, by = by }
      end
    end
  end
  return plans
end

local function get_proto_info(self, proto)
  local info = self.proto_info[proto]
  if info ~= nil then return info end
  local nc = proto.nconst or 0
  local const_meta = nil
  if nc > 0 then
    const_meta = { __index = proto.consts }
  end
  info = { plans = build_plans(proto), const_meta = const_meta }
  self.proto_info[proto] = info
  return info
end

local function new_frame_vals(info)
  local vals = {}
  if info.const_meta ~= nil then
    setmetatable(vals, info.const_meta)
  end
  return vals
end

-- ---------------------------------------------------------------------------
-- Metamethod / value helpers
-- ---------------------------------------------------------------------------
local function call_mm(self, h, a, b)
  local res = self:call(h, { n = 2, [1] = a, [2] = b })
  return res[1]
end

local function call_mm3(self, h, a, b, c)
  local res = self:call(h, { n = 3, [1] = a, [2] = b, [3] = c })
  return res[1]
end

local function call_mm_op(self, h, a, b, compound)
  if compound then return call_mm3(self, h, a, b, true) end
  return call_mm(self, h, a, b)
end

local function getmeta_field(self, v, name)
  local mt = self.metatables[v]
  if mt == nil then
    local tv = type(v)
    if tv == "string" then mt = self.string_meta end
  end
  if mt == nil then return nil end
  return mt[name]
end

local function to_number(v)
  local tv = type(v)
  if tv == "number" then return v end
  if tv == "string" then return tonumber(v) end
  return nil
end

local function gettable_depth(self, t, k, depth)
  if depth > 200 then rt_error(self, "loop in gettable") end
  local tv = type(t)
  if tv == "table" then
    local v = t[k]
    if v ~= nil then return v end
  elseif tv == "string" then
    -- fall through to string metatable __index
  else
    rt_error(self, "attempt to index a " .. tv .. " value")
  end
  local h = getmeta_field(self, t, "__index")
  if h ~= nil then
    if type(h) == "table" then
      return gettable_depth(self, h, k, depth + 1)
    elseif type(h) == "function" then
      local res = self:call(h, { n = 2, [1] = t, [2] = k })
      return res[1]
    else
      local res = self:call(h, { n = 2, [1] = t, [2] = k })
      return res[1]
    end
  end
  return nil
end

local function settable_depth(self, t, k, v, depth)
  if depth > 200 then rt_error(self, "loop in settable") end
  local tv = type(t)
  if tv ~= "table" then
    rt_error(self, "attempt to index a " .. tv .. " value")
  end
  local old = t[k]
  if old ~= nil then
    t[k] = v
    return
  end
  local m = self.metatables[t]
  local h = nil
  if m ~= nil then h = m.__newindex end
  if h ~= nil then
    if type(h) == "table" then
      return settable_depth(self, h, k, v, depth + 1)
    elseif type(h) == "function" then
      self:call(h, { n = 3, [1] = t, [2] = k, [3] = v })
      return
    else
      self:call(h, { n = 3, [1] = t, [2] = k, [3] = v })
      return
    end
  end
  t[k] = v
end

local function eq_value(self, a, b)
  if a == b then return true end
  if type(a) == "table" and type(b) == "table" then
    local ha = getmeta_field(self, a, "__eq")
    local hb = getmeta_field(self, b, "__eq")
    if ha ~= nil and hb ~= nil and ha == hb then
      local r = call_mm(self, ha, a, b)
      return (r ~= nil and r ~= false)
    end
  end
  return false
end

local function comp_handler(self, a, b, mm)
  local ta, tb = type(a), type(b)
  if (ta ~= "table" and ta ~= "userdata") or
     (tb ~= "table" and tb ~= "userdata") then
    return nil
  end
  local ha = getmeta_field(self, a, mm)
  if ha == nil then return nil end
  local hb = getmeta_field(self, b, mm)
  if hb ~= nil and hb == ha then return ha end
  return nil
end

local function compare_error(self, ta, tb)
  if ta == tb then
    rt_error(self, "attempt to compare two " .. ta .. " values")
  end
  rt_error(self, "attempt to compare " .. ta .. " with " .. tb)
end

local function lt_value(self, a, b)
  local ta, tb = type(a), type(b)
  if ta == "number" and tb == "number" then return a < b end
  if ta == "string" and tb == "string" then return a < b end
  local h = comp_handler(self, a, b, "__lt")
  if h ~= nil then
    local r = call_mm(self, h, a, b)
    return (r ~= nil and r ~= false)
  end
  compare_error(self, ta, tb)
end

local function le_value(self, a, b)
  local ta, tb = type(a), type(b)
  if ta == "number" and tb == "number" then return a <= b end
  if ta == "string" and tb == "string" then return a <= b end
  local h = comp_handler(self, a, b, "__le")
  if h ~= nil then
    local r = call_mm(self, h, a, b)
    return (r ~= nil and r ~= false)
  end
  -- Lua 5.1 fallback: a <= b  <=>  not (b < a) with the same __lt handler.
  local hlt = comp_handler(self, a, b, "__lt")
  if hlt ~= nil then
    local r = call_mm(self, hlt, b, a)
    return not (r ~= nil and r ~= false)
  end
  compare_error(self, ta, tb)
end

local function for_step_positive(stp)
  -- LuaJIT checks the sign bit of the step (including -0 as negative).
  -- NaN cannot expose its sign in pure Lua 5.1; match the common x86
  -- LuaJIT 0/0 NaN, whose sign bit is negative (non-positive direction).
  if stp ~= stp then return false end
  if stp < 0 then return false end
  if stp == 0 then return 1 / stp > 0 end
  return true
end

local function fn_add(a, b) return a + b end
local function fn_sub(a, b) return a - b end
local function fn_mul(a, b) return a * b end
local function fn_div(a, b) return a / b end
local function fn_mod(a, b) return a % b end
local function fn_pow(a, b) return a ^ b end
local function fn_idiv(a, b) return math_floor(a / b) end

local function arith_value(self, a, b, mm, fn, compound)
  local na = to_number(a)
  local nb = to_number(b)
  if na ~= nil and nb ~= nil then
    return fn(na, nb)
  end
  local h = getmeta_field(self, a, mm)
  if h == nil then h = getmeta_field(self, b, mm) end
  if h ~= nil then return call_mm_op(self, h, a, b, compound) end
  local bad = type(a)
  if na ~= nil then bad = type(b) end
  rt_error(self, "attempt to perform arithmetic on a " .. bad .. " value")
end

-- Lua BitOp / LuaJIT v3 numeric conversions (2^52+2^51 magic rounding).
local U32 = 4294967296
local I32 = 2147483648
local TOBIT_MAGIC = 6755399441055744
local HUGE = math.huge

local function tobit(x)
  if x ~= x or x == HUGE or x == -HUGE then return 0 end
  local y = x + TOBIT_MAGIC
  if y ~= y or y == HUGE or y == -HUGE then return 0 end
  if y == 0 then return 0 end
  local m = math_frexp(y)
  if m < 0 then m = -m end
  -- Low 32 raw mantissa bits, matching lj_vm_tobit()/movd low half.
  local mant = math_floor(m * 9007199254740992)
  local lo = mant % U32
  if lo < 0 then lo = lo + U32 end
  if lo >= I32 then return lo - U32 end
  return lo
end

local NIB_AND, NIB_OR, NIB_XOR = {}, {}, {}
for a = 0, 15 do
  local ra, ro, rx = {}, {}, {}
  for b = 0, 15 do
    local xa, xb = a, b
    local va, vo, vx, bit = 0, 0, 0, 1
    for k = 1, 4 do
      local ba = xa % 2; xa = math_floor(xa / 2)
      local bb = xb % 2; xb = math_floor(xb / 2)
      if ba == 1 and bb == 1 then va = va + bit end
      if ba == 1 or bb == 1 then vo = vo + bit end
      if ba ~= bb then vx = vx + bit end
      bit = bit * 2
    end
    ra[b] = va; ro[b] = vo; rx[b] = vx
  end
  NIB_AND[a] = ra; NIB_OR[a] = ro; NIB_XOR[a] = rx
end

local function to_unsigned(x)
  local n = tobit(x)
  if n < 0 then return n + U32 end
  return n
end

local function to_signed(u)
  if u >= I32 then return u - U32 end
  return u
end

local function bitwise(a, b, tbl)
  local ua = to_unsigned(a)
  local ub = to_unsigned(b)
  local res, mul = 0, 1
  for i = 1, 8 do
    local xa = ua % 16
    local xb = ub % 16
    res = res + tbl[xa][xb] * mul
    ua = math_floor(ua / 16)
    ub = math_floor(ub / 16)
    mul = mul * 16
  end
  return to_signed(res)
end

local function bit_shl(a, b)
  local u = to_unsigned(a)
  local sh = to_unsigned(b) % 32
  for i = 1, sh do
    u = u * 2
    if u >= U32 then u = u - U32 end
  end
  return to_signed(u)
end

local function bit_shr(a, b)
  local u = to_unsigned(a)
  local sh = to_unsigned(b) % 32
  for i = 1, sh do u = math_floor(u / 2) end
  return to_signed(u)
end

local function bit_sar(a, b)
  local u = tobit(a)
  local sh = to_unsigned(b) % 32
  for i = 1, sh do u = math_floor(u / 2) end
  return u
end

local function fn_band(a, b) return bitwise(a, b, NIB_AND) end
local function fn_bor(a, b) return bitwise(a, b, NIB_OR) end
local function fn_bxor(a, b) return bitwise(a, b, NIB_XOR) end
local function fn_shl(a, b) return bit_shl(a, b) end
local function fn_shr(a, b) return bit_shr(a, b) end
local function fn_sar(a, b) return bit_sar(a, b) end
local function fn_bnot(a) return -1 - tobit(a) end

local function bitop_value(self, a, b, mm, fn, compound)
  if type(a) == "number" and type(b) == "number" then
    return fn(a, b)
  end
  local h = getmeta_field(self, a, mm)
  if h == nil then h = getmeta_field(self, b, mm) end
  if h ~= nil then return call_mm_op(self, h, a, b, compound) end
  local bad = type(a)
  if type(a) == "number" then bad = type(b) end
  rt_error(self, "attempt to perform arithmetic on a " .. bad .. " value")
end

local function bnot_value(self, a)
  if type(a) == "number" then return fn_bnot(a) end
  local h = getmeta_field(self, a, "__bnot")
  if h ~= nil then return call_mm(self, h, a, a) end
  rt_error(self, "attempt to perform arithmetic on a " .. type(a) .. " value")
end

local function concat_value(self, a, b, compound)
  local ta, tb = type(a), type(b)
  if (ta == "string" or ta == "number") and (tb == "string" or tb == "number") then
    local sa
    if ta == "string" then sa = a else sa = tostring(a) end
    local sb
    if tb == "string" then sb = b else sb = tostring(b) end
    return sa .. sb
  end
  local h = getmeta_field(self, a, "__concat")
  if h == nil then h = getmeta_field(self, b, "__concat") end
  if h ~= nil then return call_mm_op(self, h, a, b, compound) end
  local bad = ta
  if ta == "string" or ta == "number" then bad = tb end
  rt_error(self, "attempt to concatenate a " .. bad .. " value")
end

-- ---------------------------------------------------------------------------
-- Frame / call machinery
-- ---------------------------------------------------------------------------
local function make_frame_args(self, clos, args)
  local p = clos.proto
  local info = get_proto_info(self, p)
  local vals = new_frame_vals(info)
  local np = p.nparams or 0
  local an = args.n or 0
  local params = p.params
  for i = 1, np do
    local v = nil
    if i <= an then v = args[i] end
    if v ~= nil then vals[params[i]] = v end
  end
  local va = nil
  if p.is_vararg then
    va = { n = 0 }
    local k = 0
    for i = np + 1, an do
      local v = args[i]
      k = k + 1
      if v ~= nil then va[k] = v end
    end
    va.n = k
  end
  return {
    closure = clos, proto = p, vals = vals, varargs = va,
    plans = info.plans,
    block = 1, prevblock = 0, pc = 1, tmp = {}, line = 0,
    ret_frame = nil, ret_mode = 0, ret_dst = nil,
  }
end

local function make_frame_call(self, clos, caller_vals, fixed, multi_id)
  local p = clos.proto
  local info = get_proto_info(self, p)
  local vals = new_frame_vals(info)
  local nf = #fixed
  local mt = nil
  if multi_id ~= nil then mt = caller_vals[multi_id] end
  local nm = 0
  if mt ~= nil then nm = mt.n or 0 end
  local nact = nf + nm
  local np = p.nparams or 0
  local params = p.params
  for i = 1, np do
    local v = nil
    if i <= nf then
      v = caller_vals[fixed[i]]
    elseif mt ~= nil then
      local j = i - nf
      if j <= nm then v = mt[j] end
    end
    if v ~= nil then vals[params[i]] = v end
  end
  local va = nil
  if p.is_vararg then
    va = { n = 0 }
    local k = 0
    for i = np + 1, nact do
      local v = nil
      if i <= nf then
        v = caller_vals[fixed[i]]
      elseif mt ~= nil then
        local j = i - nf
        if j <= nm then v = mt[j] end
      end
      k = k + 1
      if v ~= nil then va[k] = v end
    end
    va.n = k
  end
  return {
    closure = clos, proto = p, vals = vals, varargs = va,
    plans = info.plans,
    block = 1, prevblock = 0, pc = 1, tmp = {}, line = 0,
    ret_frame = nil, ret_mode = 0, ret_dst = nil,
  }
end

local function enter_block(frame, bid, prev, stats)
  frame.block = bid
  frame.prevblock = prev
  frame.pc = 1
  local plans = frame.plans
  local plan = plans and plans[bid]
  if plan == nil then
    if stats ~= nil then stats.blocks = stats.blocks + 1 end
    return
  end
  local n = plan.n
  if stats ~= nil then
    stats.blocks = stats.blocks + 1
    stats.phi_blocks = stats.phi_blocks + 1
    stats.phi_exec = stats.phi_exec + n
  end
  local tmp = frame.tmp
  local vals = frame.vals
  local srcs = plan.by[prev]
  if srcs ~= nil then
    for i = 1, n do tmp[i] = vals[srcs[i]] end
  else
    -- Fallback for unverified/malformed protos: linear pred scan.
    local phis = frame.proto.blocks[bid].phis
    for i = 1, n do
      local args = phis[i].args
      local v = nil
      for j = 1, #args do
        local a = args[j]
        if a.pred == prev then v = vals[a.val]; break end
      end
      tmp[i] = v
    end
  end
  local dsts = plan.dsts
  for i = 1, n do vals[dsts[i]] = tmp[i] end
end

local function resolve_callable(self, f, args)
  local tries = 0
  while type(f) ~= "function" do
    local h = getmeta_field(self, f, "__call")
    if h == nil then
      rt_error(self, "attempt to call a " .. type(f) .. " value")
    end
    local n = args.n or 0
    local na = { n = n + 1 }
    na[1] = f
    for i = 1, n do na[i + 1] = args[i] end
    args = na
    f = h
    tries = tries + 1
    if tries > 64 then rt_error(self, "'__call' chain too long") end
  end
  return f, args
end

local function write_result(frame, dst, mode, res)
  if mode == 1 then
    frame.vals[dst] = res[1]
  elseif mode == 2 then
    frame.vals[dst] = res
  end
end

local function build_args_table(caller_vals, fixed, multi_id, prepend)
  local n = 0
  local a = {}
  if prepend ~= nil then
    n = 1
    a[1] = prepend
  end
  for j = 1, #fixed do
    n = n + 1
    a[n] = caller_vals[fixed[j]]
  end
  if multi_id ~= nil then
    local mt = caller_vals[multi_id]
    if mt ~= nil then
      local nm = mt.n or 0
      for j = 1, nm do
        n = n + 1
        a[n] = mt[j]
      end
    end
  end
  a.n = n
  return a
end

local function deliver_return(self, frame, frames, nframes, res, stats)
  if stats ~= nil then stats.returns = stats.returns + 1 end
  local parent = frame.ret_frame
  if parent == nil then
    self.cur_chunkname = nil
    self.cur_line = 0
    return nil, nil, res
  end
  local mode = frame.ret_mode
  local rd = frame.ret_dst
  frames[nframes] = nil
  nframes = nframes - 1
  frame = parent
  if mode == 1 then
    frame.vals[rd] = res[1]
  elseif mode == 2 then
    frame.vals[rd] = res
  end
  return frame, nframes, nil
end

local function run_closure(self, fn, clos, args)
if type(clos) ~= "table" or type(clos.proto) ~= "table" then
  error("invalid closure or proto in run_closure", 0)
end
local O = self.O
local closures = self.closures
local stats = self.stats
if stats ~= nil then stats.frames = stats.frames + 1 end
local frames = {}
local nframes = 1
local frame = make_frame_args(self, clos, args)
frames[1] = frame
enter_block(frame, 1, 0, stats)

while true do
  local proto = frame.proto
  local vals = frame.vals
  local b = proto.blocks[frame.block]
  if type(b) ~= "table" or type(b.instrs) ~= "table" then
    rt_error(self, "invalid IR block " .. tostring(frame.block))
  end
  local instrs = b.instrs
  local pc = frame.pc
  if pc <= #instrs then
    local ins = instrs[pc]
    if type(ins) ~= "table" then rt_error(self, "invalid IR instruction") end
    frame.pc = pc + 1
    if ins.line ~= nil then frame.line = ins.line end
    self.cur_chunkname = proto.chunkname
    self.cur_line = frame.line or 0
    local op = ins[1]
    if stats ~= nil then stats.instr = stats.instr + 1 end
    if op == O.ADD then
      local a = vals[ins[3]]
      local bb = vals[ins[4]]
      if type(a) == "number" and type(bb) == "number" then
        vals[ins[2]] = a + bb
      else
        vals[ins[2]] = arith_value(self, a, bb, "__add", fn_add, ins[5])
      end
    elseif op == O.SUB then
      local a = vals[ins[3]]
      local bb = vals[ins[4]]
      if type(a) == "number" and type(bb) == "number" then
        vals[ins[2]] = a - bb
      else
        vals[ins[2]] = arith_value(self, a, bb, "__sub", fn_sub, ins[5])
      end
    elseif op == O.MUL then
      local a = vals[ins[3]]
      local bb = vals[ins[4]]
      if type(a) == "number" and type(bb) == "number" then
        vals[ins[2]] = a * bb
      else
        vals[ins[2]] = arith_value(self, a, bb, "__mul", fn_mul, ins[5])
      end
    elseif op == O.DIV then
      local a = vals[ins[3]]
      local bb = vals[ins[4]]
      if type(a) == "number" and type(bb) == "number" then
        vals[ins[2]] = a / bb
      else
        vals[ins[2]] = arith_value(self, a, bb, "__div", fn_div, ins[5])
      end
    elseif op == O.IDIV then
      local a = vals[ins[3]]
      local bb = vals[ins[4]]
      vals[ins[2]] = arith_value(self, a, bb, "__idiv", fn_idiv, ins[5])
    elseif op == O.MOD then
      local a = vals[ins[3]]
      local bb = vals[ins[4]]
      if type(a) == "number" and type(bb) == "number" then
        vals[ins[2]] = a % bb
      else
        vals[ins[2]] = arith_value(self, a, bb, "__mod", fn_mod, ins[5])
      end
    elseif op == O.POW then
      local a = vals[ins[3]]
      local bb = vals[ins[4]]
      if type(a) == "number" and type(bb) == "number" then
        vals[ins[2]] = a ^ bb
      else
        vals[ins[2]] = arith_value(self, a, bb, "__pow", fn_pow, ins[5])
      end
    elseif op == O.BAND then
      vals[ins[2]] = bitop_value(self, vals[ins[3]], vals[ins[4]], "__band", fn_band, ins[5])
    elseif op == O.BOR then
      vals[ins[2]] = bitop_value(self, vals[ins[3]], vals[ins[4]], "__bor", fn_bor, ins[5])
    elseif op == O.BXOR then
      vals[ins[2]] = bitop_value(self, vals[ins[3]], vals[ins[4]], "__bxor", fn_bxor, ins[5])
    elseif op == O.SHL then
      vals[ins[2]] = bitop_value(self, vals[ins[3]], vals[ins[4]], "__shl", fn_shl, ins[5])
    elseif op == O.SHR then
      vals[ins[2]] = bitop_value(self, vals[ins[3]], vals[ins[4]], "__shr", fn_shr, ins[5])
    elseif op == O.SAR then
      vals[ins[2]] = bitop_value(self, vals[ins[3]], vals[ins[4]], "__sar", fn_sar, ins[5])
    elseif op == O.BNOT then
      vals[ins[2]] = bnot_value(self, vals[ins[3]])
    elseif op == O.CONCAT then
      local a = vals[ins[3]]
      local bb = vals[ins[4]]
      local ta, tb = type(a), type(bb)
      if (ta == "string" or ta == "number") and (tb == "string" or tb == "number") then
        if ta == "number" then a = tostring(a) end
        if tb == "number" then bb = tostring(bb) end
        vals[ins[2]] = a .. bb
      else
        vals[ins[2]] = concat_value(self, a, bb, ins[5])
      end
    elseif op == O.EQ then
      vals[ins[2]] = eq_value(self, vals[ins[3]], vals[ins[4]])
    elseif op == O.NE then
      vals[ins[2]] = not eq_value(self, vals[ins[3]], vals[ins[4]])
    elseif op == O.LT then
      vals[ins[2]] = lt_value(self, vals[ins[3]], vals[ins[4]])
    elseif op == O.LE then
      vals[ins[2]] = le_value(self, vals[ins[3]], vals[ins[4]])
    elseif op == O.GT then
      vals[ins[2]] = lt_value(self, vals[ins[4]], vals[ins[3]])
    elseif op == O.GE then
      vals[ins[2]] = le_value(self, vals[ins[4]], vals[ins[3]])
    elseif op == O.UNM then
      local a = vals[ins[3]]
      if type(a) == "number" then
        vals[ins[2]] = -a
      else
        local na = to_number(a)
        if na ~= nil then
          vals[ins[2]] = -na
        else
          local h = getmeta_field(self, a, "__unm")
          if h ~= nil then
            vals[ins[2]] = call_mm(self, h, a, a)
          else
            rt_error(self, "attempt to perform arithmetic on a " .. type(a) .. " value")
          end
        end
      end
    elseif op == O.NOT then
      local a = vals[ins[3]]
      vals[ins[2]] = (a == nil or a == false)
    elseif op == O.LEN then
      local a = vals[ins[3]]
      local ta = type(a)
      if ta == "string" or ta == "table" then
        vals[ins[2]] = #a
      else
        rt_error(self, "attempt to get length of a " .. ta .. " value")
      end
    elseif op == O.TONUM then
      local v = vals[ins[3]]
      local n = tonumber(v)
      if n == nil then
        local k = ins[4]
        if k == 1 then rt_error(self, "'for' initial value must be a number")
        elseif k == 2 then rt_error(self, "'for' limit must be a number")
        else rt_error(self, "'for' step must be a number") end
      end
      vals[ins[2]] = n
    elseif op == O.FORCMP then
      local idx = vals[ins[3]]
      local lim = vals[ins[4]]
      local stp = vals[ins[5]]
      if for_step_positive(stp) then
        vals[ins[2]] = (idx <= lim)
      else
        vals[ins[2]] = (idx >= lim)
      end
    elseif op == O.TUPLEGET then
      local t = vals[ins[3]]
      if t ~= nil then
        vals[ins[2]] = t[ins[4] + 1]
      else
        vals[ins[2]] = nil
      end
    elseif op == O.VARARG1 then
      local va = frame.varargs
      if va ~= nil then vals[ins[2]] = va[1] else vals[ins[2]] = nil end
    elseif op == O.VARARGM then
      local va = frame.varargs
      if va ~= nil then vals[ins[2]] = va else vals[ins[2]] = EMPTY_TUPLE end
    elseif op == O.VARGT then
      local va = frame.varargs
      local n = 0
      if va ~= nil then n = va.n or 0 end
      local t = {}
      for i = 1, n do t[i] = va[i] end
      t.n = n
      vals[ins[2]] = t
    elseif op == O.CELLNEW then
      vals[ins[2]] = { v = vals[ins[3]] }
    elseif op == O.CELLGET then
      local c = vals[ins[3]]
      if type(c) ~= "table" then rt_error(self, "bad CELL in IR") end
      vals[ins[2]] = c.v
    elseif op == O.CELLSET then
      local c = vals[ins[2]]
      if type(c) ~= "table" then rt_error(self, "bad CELL in IR") end
      c.v = vals[ins[3]]
    elseif op == O.GETGLOBAL then
      local key = vals[ins[3]]
      vals[ins[2]] = gettable_depth(self, self.globals, key, 0)
    elseif op == O.SETGLOBAL then
      local key = vals[ins[2]]
      local v = vals[ins[3]]
      settable_depth(self, self.globals, key, v, 0)
    elseif op == O.GETUPVAL then
      local uv = frame.closure.upvals and frame.closure.upvals[ins[3]]
      if type(uv) ~= "table" then rt_error(self, "bad UPVAL in IR") end
      vals[ins[2]] = uv.v
    elseif op == O.SETUPVAL then
      local uv = frame.closure.upvals and frame.closure.upvals[ins[2]]
      if type(uv) ~= "table" then rt_error(self, "bad UPVAL in IR") end
      uv.v = vals[ins[3]]
    elseif op == O.GETTABLE then
      vals[ins[2]] = gettable_depth(self, vals[ins[3]], vals[ins[4]], 0)
    elseif op == O.SETTABLE then
      settable_depth(self, vals[ins[2]], vals[ins[3]], vals[ins[4]], 0)
    elseif op == O.NEWTABLE then
      vals[ins[2]] = {}
    elseif op == O.SETLISTM then
      local t = vals[ins[2]]
      local start = ins[3]
      local tp = vals[ins[4]]
      if tp ~= nil then
        for j = 1, tp.n do
          t[start + j - 1] = tp[j]
        end
      end
    elseif op == O.CALL0 or op == O.CALL1 or op == O.CALLM then
      if stats ~= nil then stats.calls = stats.calls + 1 end
      local mode, dst, callee, fixed, mid
      if op == O.CALL0 then
        mode = 0; dst = nil; callee = vals[ins[2]]; fixed = ins[3]; mid = ins[4]
      elseif op == O.CALL1 then
        mode = 1; dst = ins[2]; callee = vals[ins[3]]; fixed = ins[4]; mid = ins[5]
      else
        mode = 2; dst = ins[2]; callee = vals[ins[3]]; fixed = ins[4]; mid = ins[5]
      end
      if type(callee) == "function" then
        local clos2 = closures[callee]
        if clos2 ~= nil then
          if nframes >= (self.max_frames or 10000) then
            rt_error(self, "stack overflow")
          end
          local child = make_frame_call(self, clos2, vals, fixed, mid)
          child.ret_frame = frame
          child.ret_mode = mode
          child.ret_dst = dst
          nframes = nframes + 1
          frames[nframes] = child
          frame = child
          if stats ~= nil then
            stats.vm_calls = stats.vm_calls + 1
            stats.frames = stats.frames + 1
          end
          enter_block(child, 1, 0, stats)
        else
          if stats ~= nil then stats.host_calls = stats.host_calls + 1 end
          local a = build_args_table(vals, fixed, mid, nil)
          local res = call_host_function(self, callee, a)
          write_result(frame, dst, mode, res)
        end
      else
        local a = build_args_table(vals, fixed, mid, nil)
        local fn2, na = resolve_callable(self, callee, a)
        local clos2 = closures[fn2]
        if clos2 ~= nil then
          if nframes >= (self.max_frames or 10000) then
            rt_error(self, "stack overflow")
          end
          local child = make_frame_args(self, clos2, na)
          child.ret_frame = frame
          child.ret_mode = mode
          child.ret_dst = dst
          nframes = nframes + 1
          frames[nframes] = child
          frame = child
          if stats ~= nil then
            stats.vm_calls = stats.vm_calls + 1
            stats.frames = stats.frames + 1
          end
          enter_block(child, 1, 0, stats)
        else
          if stats ~= nil then stats.host_calls = stats.host_calls + 1 end
          local res = call_host_function(self, fn2, na)
          write_result(frame, dst, mode, res)
        end
      end
    elseif op == O.CLOSURE then
      local child_proto = proto.protos and proto.protos[ins[3]]
      if type(child_proto) ~= "table" then rt_error(self, "bad CLOSURE proto in IR") end
      local srcs = ins[4]
      if type(srcs) ~= "table" or #srcs ~= (child_proto.nupvals or 0) then
        rt_error(self, "bad CLOSURE sources in IR")
      end
      local ups = {}
      for si = 1, #srcs do
        local src = srcs[si]
        if src.kind == 0 then
          local cell = vals[src.val]
          if type(cell) ~= "table" then rt_error(self, "bad CLOSURE cell in IR") end
          ups[si] = cell
        elseif src.kind == 1 then
          local uv = frame.closure.upvals and frame.closure.upvals[src.idx]
          if type(uv) ~= "table" then rt_error(self, "bad CLOSURE upval in IR") end
          ups[si] = uv
        else
          rt_error(self, "bad CLOSURE source kind in IR")
        end
      end
      local cf = function() end
      closures[cf] = { proto = child_proto, upvals = ups }
      vals[ins[2]] = cf
    else
      rt_error(self, "unknown SSA opcode: " .. tostring(op))
    end
  else
    local term = b.term
    if type(term) ~= "table" then rt_error(self, "missing IR terminator") end
    if term.line ~= nil then frame.line = term.line end
    self.cur_chunkname = proto.chunkname
    self.cur_line = frame.line or 0
    local top = term[1]
    if top == O.JMP then
      local prev = frame.block
      enter_block(frame, term.target, prev, stats)
    elseif top == O.BR then
      local cond = vals[term.cond]
      local target
      if cond ~= nil and cond ~= false then target = term.t else target = term.f end
      local prev = frame.block
      enter_block(frame, target, prev, stats)
    elseif top == O.RETURN then
      local fvals = term.vals
      local n = #fvals
      local mt = nil
      if term.multi ~= nil then mt = vals[term.multi] end
      local nm = 0
      if mt ~= nil then nm = mt.n or 0 end
      local total = n + nm
      local res = { n = total }
      for i = 1, n do res[i] = vals[fvals[i]] end
      if mt ~= nil then
        for i = 1, nm do res[n + i] = mt[i] end
      end
      local newframe, newn, out =
        deliver_return(self, frame, frames, nframes, res, stats)
      if out ~= nil then return out end
      frame, nframes = newframe, newn
    elseif top == O.TAILCALL then
      if stats ~= nil then
        stats.calls = stats.calls + 1
        stats.tail_calls = (stats.tail_calls or 0) + 1
      end
      local callee = vals[term.callee]
      local fixed = term.args
      local mid = term.multi
      local guestclos, guestargs, hostfn, hostargs
      if type(callee) == "function" then
        local clos2 = closures[callee]
        if clos2 ~= nil then
          guestclos = clos2
        else
          hostfn = callee
          hostargs = build_args_table(vals, fixed, mid, nil)
        end
      else
        local a = build_args_table(vals, fixed, mid, nil)
        local fn2, na = resolve_callable(self, callee, a)
        local clos2 = closures[fn2]
        if clos2 ~= nil then
          guestclos = clos2
          guestargs = na
        else
          hostfn = fn2
          hostargs = na
        end
      end
      if guestclos ~= nil then
        local child
        if guestargs ~= nil then
          child = make_frame_args(self, guestclos, guestargs)
        else
          child = make_frame_call(self, guestclos, vals, fixed, mid)
        end
        child.ret_frame = frame.ret_frame
        child.ret_mode = frame.ret_mode
        child.ret_dst = frame.ret_dst
        frames[nframes] = child
        frame = child
        if stats ~= nil then stats.vm_calls = stats.vm_calls + 1 end
        enter_block(child, 1, 0, stats)
      else
        if stats ~= nil then stats.host_calls = stats.host_calls + 1 end
        local res = call_host_function(self, hostfn, hostargs)
        local newframe, newn, out =
          deliver_return(self, frame, frames, nframes, res, stats)
        if out ~= nil then return out end
        frame, nframes = newframe, newn
      end
    else
      rt_error(self, "unknown terminator opcode: " .. tostring(top))
    end
  end
end
end

-- ---------------------------------------------------------------------------
-- VM object and public API
-- ---------------------------------------------------------------------------
local V = {}

function V:getmeta(v)
  if type(v) == "table" then
    return self.metatables[v]
  elseif type(v) == "string" then
    return self.string_meta
  end
  return nil
end

function V:setmeta(t, mt)
  if mt == nil then
    self.metatables[t] = nil
  else
    self.metatables[t] = mt
  end
end

function V:gettable(t, k)
  return gettable_depth(self, t, k, 0)
end

function V:settable(t, k, v)
  settable_depth(self, t, k, v, 0)
end

local function invoke_call(self, fn, args)
  if args == nil then args = { n = 0 } end
  if type(fn) == "function" then
    local clos = self.closures[fn]
    if clos ~= nil then
      return run_closure(self, fn, clos, args)
    end
  end
  local f, na = resolve_callable(self, fn, args)
  local clos = self.closures[f]
  if clos ~= nil then
    return run_closure(self, f, clos, na)
  end
  return pack(f(unpack(na, 1, na.n or 0)))
end

function V:call(fn, args)
  if args == nil then args = { n = 0 } end
  local depth = (self.host_depth or 0) + 1
  local limit = self.max_reentry or 256
  if depth > limit then
    rt_error(self, "stack overflow")
  end
  self.host_depth = depth
  local ok, res = pcall(invoke_call, self, fn, args)
  self.host_depth = depth - 1
  if not ok then
    error(res, 0)
  end
  return res
end

function V:call_proto(proto, args)
  if args == nil then args = { n = 0 } end
  if type(proto) ~= "table" or type(proto.blocks) ~= "table" or
     type(proto.blocks[1]) ~= "table" or type(proto.params) ~= "table" or
     type(proto.consts) ~= "table" then
    error("invalid proto passed to call_proto", 0)
  end
  local clos = { proto = proto, upvals = {} }
  return run_closure(self, nil, clos, args)
end

function M.new(lib, opcodes)
  local vm = {
    O = opcodes.O,
    names = opcodes.names,
    lib = lib,
    metatables = setmetatable({}, { __mode = "k" }),
    closures = setmetatable({}, { __mode = "k" }),
    proto_info = setmetatable({}, { __mode = "k" }),
    globals = {},
    string_meta = nil,
    string_lib = nil,
    stats = nil,
    max_frames = 10000,
    max_reentry = 256,
    host_depth = 0,
    cur_chunkname = nil,
    cur_line = 0,
  }
  setmetatable(vm, { __index = V })
  local G = lib.make(vm)
  vm.globals = G
  vm.string_lib = G.string
  vm.string_meta = { __index = G.string }
  return vm
end

return M
