-- LuaJIT v3 XI-SSA M4: read-only table loads in XI-built numeric-loop root
-- traces. Covers API/stats isolation, accepted/rejected shapes, genuine trace
-- evidence, differential table/numeric semantics, guard/deopt progress,
-- clean aborts, serialization/preload, lifecycle and -joff. Deterministic
-- stdout (PASS/FAIL only). Pure Lua 5.1/LuaJIT syntax.

local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")
local unpack_fn = unpack or table.unpack

local maininfo = debug.getinfo(1, "f")
local mainfn = maininfo and maininfo.func
if mainfn then jitmod.off(mainfn) end
local jit_on = jitmod.status()

-- M6 keeps the v4 M4 table-loop metadata contract and widens the accepted loop
-- shape with branch/PHI control flow and raw table stores; rejection texts are
-- the active M6 texts.
local M4_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local PROTO_ERR = "prototype has unsupported flags for M8 JIT"

local checks, failures = 0, 0
local MAX_FAIL_PRINT = 80
local printed = 0

local function check(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    if printed < MAX_FAIL_PRINT then
      printed = printed + 1
      print("FAIL " .. tostring(label))
    end
  end
  return cond
end

local function eq(got, want, label)
  return check(got == want, label .. " (got " .. tostring(got) ..
                            ", want " .. tostring(want) .. ")")
end

local function fresh(src)
  return assert(loadstring(src))()
end

local function A(...)
  return { n = select("#", ...), ... }
end

local function pack(...)
  return { n = select("#", ...), ... }
end

local function fmt(v)
  local tv = type(v)
  if tv == "number" then
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" end
    if v == -math.huge then return "-inf" end
    if v == 0 and 1 / v < 0 then return "-0" end
    return string.format("%.17g", v)
  elseif tv == "string" then
    return string.format("%q", v)
  elseif tv == "nil" or tv == "boolean" then
    return tostring(v)
  elseif tv == "table" then
    return "<table>"
  elseif tv == "function" then
    return "<function>"
  end
  return "<" .. tv .. ">"
end

local function capture(f, args)
  args = args or A()
  local p = pack(pcall(f, unpack_fn(args, 1, args.n)))
  local out = {}
  for i = 1, p.n do out[i] = fmt(p[i]) end
  return table.concat(out, "|")
end

local function same_result(label, a, b, args)
  local ca, cb = capture(a, args), capture(b, args)
  check(ca == cb, label .. ": " .. ca .. " vs " .. cb)
  return ca
end

local function jitstats_shape(label)
  local s = xi.jit.stats()
  check(type(s) == "table", label .. ": stats table")
  local keys = { "compile_attempts", "compile_rejections",
                 "trace_built", "trace_aborts" }
  for _, k in ipairs(keys) do
    local v = s[k]
    check(type(v) == "number" and v >= 0 and v == math.floor(v),
          label .. ": stats field " .. k)
  end
  return s
end

local function m2stats_copy()
  local s = xi.stats()
  return {
    compiled = s.compiled, rejected = s.rejected, fallbacks = s.fallbacks,
    executed = s.executed, xi_insns = s.xi_insns, reused = s.reused,
    midfallbacks = s.midfallbacks, deopts = s.deopts
  }
end

local function m2stats_equal(a, b)
  for k, v in pairs(a) do
    if b[k] ~= v then return false, k end
  end
  return true
end

local function bc_snapshot(f)
  local t = {}
  for pc = 0, 255 do
    local ins = ju.funcbc(f, pc)
    if ins == nil then break end
    t[pc + 1] = ins
  end
  return t
end

local function bc_equal(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

-- Test-driver helpers (including hot-call prototypes and loops) stay out of
-- the global JIT stats so side-trace assertions only observe targets.
jitmod.off(check)
jitmod.off(eq)
jitmod.off(fresh)
jitmod.off(A)
jitmod.off(pack)
jitmod.off(fmt)
jitmod.off(capture)
jitmod.off(same_result)
jitmod.off(jitstats_shape)
jitmod.off(m2stats_copy)
jitmod.off(m2stats_equal)
jitmod.off(bc_snapshot)
jitmod.off(bc_equal)

-- ---------------------------------------------------------------------------
-- API, selftest and v4 stats shape
-- ---------------------------------------------------------------------------
do
  eq(type(xi.jit), "table", "xi.jit table")
  eq(type(xi.jit.compile), "function", "xi.jit.compile")
  eq(type(xi.jit.stats), "function", "xi.jit.stats")
  eq(type(xi.jit.statsreset), "function", "xi.jit.statsreset")
  check(jitmod.xi == xi, "jit.xi module identity")
  check(jitmod.xi.jit == xi.jit, "jit.xi.jit table identity")
  check(xi._verify_selftest() == true, "M4 verifier selftest")
  jitstats_shape("initial")
  xi.jit.statsreset()
  local z = jitstats_shape("reset")
  eq(z.compile_attempts, 0, "reset attempts")
  eq(z.compile_rejections, 0, "reset rejections")
  eq(z.trace_built, 0, "reset trace_built")
  eq(z.trace_aborts, 0, "reset trace_aborts")

  local a = xi.jit.compile(42)
  local b, e = xi.jit.compile(print)
  local c, d = xi.jit.compile()
  check(a == nil and e == "expected a Lua function" and c == nil and
        d == "expected a Lua function", "non-function rejection")
  local s = xi.jit.stats()
  eq(s.compile_attempts, 3, "non-function attempts")
  eq(s.compile_rejections, 3, "non-function rejections")
end

-- ---------------------------------------------------------------------------
-- Accepted M4 shapes: compile and warm a real root trace per shape
-- ---------------------------------------------------------------------------
local function compile_and_warm(label, src, args, expected)
  local f = fresh(src)
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, label .. " accepted compile: " .. tostring(err))
  if not w then return nil, nil end
  check(type(w) == "function" and w ~= f, label .. " C wrapper")
  local ok = true
  for k = 1, 140 do
    local p = pack(pcall(w, unpack_fn(args, 1, args.n)))
    if not p[1] or p[2] ~= expected then ok = false break end
  end
  check(ok, label .. " warm result")
  local trace = ju.funcinfo(f).trace
  if jit_on then
    check(trace > 0, label .. " trace built")
  else
    eq(trace, 0, label .. " -joff trace zero")
  end
  same_result(label .. " differential", w, fresh(src), args)
  return f, w
end
jitmod.off(compile_and_warm)

do
  xi.statsreset()
  xi.jit.statsreset()
  local tt = { [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, x = 10 }
  local accepted = {
    { "tgets",
      [[return function(t,n) local i=0 local s=0
        while i<n do s=s+t.x i=i+1 end return s end]],
      A(tt, 5), 50 },
    { "tgetb",
      [[return function(t,n) local i=0 local s=0
        while i<n do s=s+t[1] i=i+1 end return s end]],
      A(tt, 5), 10 },
    { "tgetv_phi",
      [[return function(t,n) local i=0 local s=0
        while i<n do s=s+t[i] i=i+1 end return s end]],
      A(tt, 5), 15 },
    { "tgetv_const",
      [[return function(t,n) local i=0 local s=0
        while i<n do s=s+t[2] i=i+1 end return s end]],
      A(tt, 5), 15 },
    { "tgetv_param_key",
      [[return function(t,n,k) local i=0 local s=0
        while i<n do s=s+t[k] i=i+1 end return s end]],
      A(tt, 5, 2), 15 },
    { "table_alias",
      [[return function(t,n) local u=t local i=0 local s=0
        while i<n do s=s+u[i] i=i+1 end return s end]],
      A(tt, 5), 15 },
    { "multiple_bases",
      [[return function(a,b,n) local i=0 local s=0
        while i<n do s=s+a[i]+b.x i=i+1 end return s end]],
      A(tt, { x = 7 }, 5), 50 },
    { "header_tgets",
      [[return function(t,n) local i=0 local s=0
        while i<t.n do s=s+i i=i+1 end return s end]],
      A({ n = 5 }, 5), 10 },
    { "header_tgetv_phi",
      [[return function(t,n) local i=0 local s=0
        while t[i] < t.n do s=s+i i=i+1 end return s end]],
      A({ [0] = 0, [1] = 1, [2] = 2, [3] = 3, [4] = 4, n = 4 }, 4), 6 },
    { "header_tgets_gt",
      [[return function(t,n) local i=0 local s=0
        while t.x > i do s=s+i i=i+1 end return s end]],
      A({ x = 5 }, 5), 10 },
    { "header_arith_tgetb",
      [[return function(t,n) local i=0 local s=0
        while i+t[1]<n do s=s+i i=i+1 end return s end]],
      A({ [1] = 2 }, 10), 28 },
  }
  for _, c in ipairs(accepted) do
    compile_and_warm(c[1], c[2], c[3], c[4])
  end
  local st = xi.stats()
  eq(st.compiled, 0, "M4 accepted compile leaves M2 compiled zero")
  eq(st.executed, 0, "M4 accepted warm leaves M2 executed zero")
  eq(st.fallbacks, 0, "M4 accepted warm leaves M2 fallbacks zero")
end

-- ---------------------------------------------------------------------------
-- Rejected shapes, exact message, stats/bytecode/dump/M2 isolation
-- ---------------------------------------------------------------------------
do
  local rejects = {
    { "upvalue",
      [[local u=1
        return function(n) local i=0 local s=0
        while i<n do s=s+u i=i+1 end return s end]], M4_ERR },
    { "call",
      [[local function id(x) return x end
        return function(n) local i=0 local s=0
        while i<n do s=s+id(i) i=i+1 end return s end]], M4_ERR },
    { "alloc",
      [[return function(n) local i=0
        while i<n do local t={} i=i+1 end return i end]], M4_ERR },
    { "nested_loop",
      [[return function(n) local i=0 local s=0
        while i<n do local j=0 while j<2 do s=s+j j=j+1 end i=i+1 end
        return s end]], M4_ERR },
    { "return_in_loop",
      [[return function(n) local i=0 local s=0
        while i<n do if i==2 then return s end s=s+i i=i+1 end
        return s end]], M4_ERR },
    { "two_loops",
      [[return function(n) local i=0 local s=0
        while i<n do s=s+i i=i+1 end
        local j=0 while j<n do s=s+j j=j+1 end return s end]], M4_ERR },
    { "store_value_string",
      [[return function(n) local u={} local i=0
        while i<n do u[1]="x" i=i+1 end return u end]], M4_ERR },
    { "store_dynamic_key",
      [[return function(t,n) local i=0 local s=0
        while i<n do t[i+1]=i s=s+i i=i+1 end return s end]], M4_ERR },
    { "dynamic_table_key",
      [[return function(t,n) local i=0 local s=0
        while i<n do s=s+t[i+1] i=i+1 end return s end]], M4_ERR },
    { "tget_result_as_base",
      [[return function(t,n) local i=0 local s=0
        while i<n do s=s+t[i][1] i=i+1 end return s end]], M4_ERR },
    { "tget_result_loop_carried",
      [[return function(t,n) local i=0 local x=0
        while i<n do x=t[i] i=i+1 end return x end]], M4_ERR },
    { "table_phi_loop_carried",
      [[return function(a,b,n) local u=a local i=0 local s=0
        while i<n do s=s+u[i] u=b i=i+1 end return s end]], M4_ERR },
    { "string_variable_key",
      [[return function(t,n) local s="x" local i=0 local r=0
        while i<n do r=r+t[s] i=i+1 end return r end]], M4_ERR },
    { "boolean_constant_key",
      [[return function(t,n) local i=0 local r=0
        while i<n do r=r+t[true] i=i+1 end return r end]], M4_ERR },
    { "tget_result_equality",
      [[return function(t,n) local i=0 local r=0
        while t[i] == 1 do r=r+i i=i+1 end return r end]], M4_ERR },
    { "string_concat",
      [[return function(n) local i=0 local s=0
        while i<n do s=s.."x" i=i+1 end return s end]], nil },
    { "length",
      [[return function(t,n) local i=0 local r=0
        while i<n do r=r+#t i=i+1 end return r end]], nil },
    { "for_loop",
      [[return function(n) local s=0
        for i=1,n do s=s+i end return s end]], nil },
    { "global_read",
      [[return function(n) local i=0 local s=0
        while i<n do s=s+_G i=i+1 end return s end]], nil },
    { "vararg",
      [[return function(n,...) local i=0 local s=0
        while i<n do s=s+i i=i+1 end return s end]], PROTO_ERR },
    { "child_proto",
      [[return function(n)
        local function inner() return n end
        local i=0 local s=0
        while i<n do s=s+i i=i+1 end return s end]], PROTO_ERR },
  }
  local function reject_loop_body(f)
    for k = 1, 100 do f(3) end
  end
  local function reject_call_loop(f)
    pcall(reject_loop_body, f)
  end
  jitmod.off(reject_loop_body)
  jitmod.off(reject_call_loop)
  for _, c in ipairs(rejects) do
    local label, src, want = c[1], c[2], c[3]
    local f = fresh(src)
    local orig_bc = bc_snapshot(f)
    local orig_dump = string.dump(f)
    local m2before = m2stats_copy()
    local js0 = xi.jit.stats()
    local w, err = xi.jit.compile(f)
    check(w == nil, "reject " .. label .. ": no wrapper")
    check(type(err) == "string" and #err > 0,
          "reject " .. label .. ": error string")
    if want then eq(err, want, "reject " .. label .. ": message") end
    local js1 = xi.jit.stats()
    eq(js1.compile_attempts, js0.compile_attempts + 1,
       "reject " .. label .. ": attempts")
    eq(js1.compile_rejections, js0.compile_rejections + 1,
       "reject " .. label .. ": rejections")
    eq(js1.trace_built, js0.trace_built,
       "reject " .. label .. ": no trace built")
    check(bc_equal(bc_snapshot(f), orig_bc),
          "reject " .. label .. ": bytecode untouched")
    check(string.dump(f) == orig_dump,
          "reject " .. label .. ": dump untouched")
    local same, why = m2stats_equal(m2stats_copy(), m2before)
    check(same, "reject " .. label .. ": M2 stats untouched" ..
                 (why and (" (" .. why .. ")") or ""))
    reject_call_loop(f)
    eq(xi.jit.stats().trace_built, js1.trace_built,
       "reject " .. label .. ": no XI trace built after calls")
  end

  -- M6 accepts raw stores to outside-loop local/parameter tables.
  do
    local accepted = {
      { "local_store", [[return function(n) local u={} local i=0 local s=0
        while i<n do u[1]=i s=s+u[1] i=i+1 end return s end]], A(10) },
      { "table_store_param", [[return function(t,n) local i=0 local r=0
        while i<n do t[1]=i r=r+t[1] i=i+1 end return r end]], A({}, 10) },
      { "branch_with_store", [[return function(t,n,a) local u={} local i=0 local s=0
        while i<n do if a>0 then u[1]=i end s=s+i i=i+1 end
        return s end]], A({}, 10, 1) },
    }
    for _, c in ipairs(accepted) do
      local label, src, args = c[1], c[2], c[3]
      local f = fresh(src)
      local bc0 = bc_snapshot(f)
      local dump0 = string.dump(f)
      local m2_0 = m2stats_copy()
      local js0 = xi.jit.stats()
      local w, err = xi.jit.compile(f)
      check(w ~= nil and err == nil,
            "M6 accepted " .. label .. ": " .. tostring(err))
      local js1 = xi.jit.stats()
      eq(js1.compile_attempts, js0.compile_attempts + 1,
         "M6 accepted " .. label .. " attempts")
      eq(js1.compile_rejections, js0.compile_rejections,
         "M6 accepted " .. label .. " no rejection")
      check(bc_equal(bc_snapshot(f), bc0) and string.dump(f) == dump0,
            "M6 accepted " .. label .. " compile leaves bytecode/dump")
      local same, why = m2stats_equal(m2stats_copy(), m2_0)
      check(same, "M6 accepted " .. label .. " M2 stats untouched" ..
                   (why and (" (" .. why .. ")") or ""))
      if w then
        local oracle = fresh(src)
        jitmod.off(oracle)
        same_result("M6 accepted " .. label .. " differential",
                    w, oracle, args)
      end
    end
  end

  local f = fresh([[return function(a,b) return a+b end]])
  local mw = assert(xi.compile(f))
  local before_bc = bc_snapshot(f)
  local before_dump = string.dump(f)
  local m2before = m2stats_copy()
  local w, err = xi.jit.compile(f)
  check(w == nil and err == M4_ERR, "M2 non-loop shape rejected")
  check(bc_equal(bc_snapshot(f), before_bc) and
        string.dump(f) == before_dump,
        "M2 shape rejection leaves bytecode/dump untouched")
  local same, why = m2stats_equal(m2stats_copy(), m2before)
  check(same, "M2 shape rejection leaves M2 stats untouched" ..
               (why and (" (" .. why .. ")") or ""))
  eq(mw(2, 3), 5, "M2 wrapper still works after JIT rejection")
end

-- ---------------------------------------------------------------------------
-- Genuine XI-built table trace evidence (jit.util IR/snapshot/mcode/patch)
-- ---------------------------------------------------------------------------
local TRACE_SRC = [[return function(t,n)
  local i = 0
  local s = 0
  while i < n do
    s = s + t.x + t[1] + t[i]
    i = i + 1
  end
  return s
end]]
local TRACE_T = { [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, x = 10 }

do
  xi.statsreset()
  xi.jit.statsreset()
  local f = fresh(TRACE_SRC)
  local orig_bc = bc_snapshot(f)
  local orig_dump = string.dump(f)
  local m2before = m2stats_copy()
  local w = assert(xi.jit.compile(f))
  local ok = true
  for k = 1, 200 do
    if w(TRACE_T, 5) ~= 75 then ok = false break end
  end
  check(ok, "trace evidence warm result")
  local js = jitstats_shape("trace evidence")
  eq(js.compile_attempts, 1, "trace evidence attempts")
  eq(js.compile_rejections, 0, "trace evidence rejections")
  if jit_on then
    eq(js.trace_built, 1, "trace evidence trace_built")
    eq(js.trace_aborts, 0, "trace evidence trace_aborts")
  else
    eq(js.trace_built, 0, "-joff trace evidence built zero")
    eq(js.trace_aborts, 0, "-joff trace evidence aborts zero")
  end
  local same, why = m2stats_equal(m2stats_copy(), m2before)
  check(same, "trace evidence M2 stats untouched" ..
               (why and (" (" .. why .. ")") or ""))
  local trace = ju.funcinfo(f).trace
  if jit_on then
    check(trace > 0, "XI table trace number")
    local changed = {}
    local new_bc = bc_snapshot(f)
    for pc = 1, #orig_bc do
      if new_bc[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc end
    end
    eq(#changed, 1, "exactly one bytecode patch site")
    local loop_pc = #changed == 1 and (changed[1] - 1) or -1
    check(loop_pc >= 0, "patched loop PC located")
    if loop_pc >= 0 then
      eq(bit.band(orig_bc[loop_pc + 1], 0xff), 85,
         "original patch site is BC_LOOP")
      eq(bit.band(new_bc[loop_pc + 1], 0xff), 87,
         "patched site is BC_JLOOP")
    end
    local ti = ju.traceinfo(trace)
    check(type(ti) == "table", "traceinfo table")
    if type(ti) == "table" then
      eq(ti.linktype, "loop", "table root trace linktype loop")
      eq(ti.link, trace, "table root trace self-link")
      check(ti.nins > 0, "table trace has IR instructions")
      check(ti.nexit >= 3, "table trace has entry/table/exit snapshots")
      local nloop, nphi, nsload, nsload_tab, nsload_num = 0, 0, 0, 0, 0
      local nfload_tab, naref, nhref, nload, nabc, nadd, ncmp, nconv = 0, 0, 0, 0, 0, 0, 0, 0
      local forbidden = {
        [60] = "UREFO", [61] = "UREFC", [74] = "ASTORE", [75] = "HSTORE",
        [76] = "USTORE", [77] = "FSTORE", [78] = "XSTORE",
        [81] = "TNEW", [82] = "TDUP", [83] = "CNEW", [84] = "CNEWI",
        [85] = "BUFHDR", [86] = "BUFPUT", [87] = "BUFSTR",
        [88] = "TBAR", [89] = "OBAR", [90] = "XBAR",
        [93] = "TOSTR", [94] = "STRTO",
        [95] = "CALLN", [96] = "CALLA", [97] = "CALLL",
        [98] = "CALLS", [99] = "CALLXS", [100] = "CARG"
      }
      for i = 1, ti.nins do
        local m, ot, op1, op2, prev = ju.traceir(trace, i)
        local op = math.floor(ot / 256)
        local typ = ot % 256
        local base = bit.band(typ, 0x1f)
        check(forbidden[op] == nil,
              "table trace forbids IR op " .. tostring(forbidden[op] or op))
        if op == 17 then nloop = nloop + 1 end
        if op == 19 then nphi = nphi + 1 end
        if op == 71 then
          nsload = nsload + 1
          if base == 11 then nsload_tab = nsload_tab + 1 end
          if base == 14 then nsload_num = nsload_num + 1 end
        elseif op == 69 and base == 11 then
          nfload_tab = nfload_tab + 1
        elseif op == 56 then naref = naref + 1
        elseif op == 57 or op == 58 then nhref = nhref + 1
        elseif op == 66 or op == 67 then nload = nload + 1
        elseif op == 10 then nabc = nabc + 1
        elseif op == 41 then nadd = nadd + 1
        elseif op == 91 then nconv = nconv + 1
        end
        if op >= 0 and op <= 9 then
          ncmp = ncmp + 1
          check(bit.band(typ, 0x80) ~= 0, "table compare is a guard")
        end
      end
      eq(nloop, 1, "table trace exactly one IR_LOOP")
      check(nphi >= 2, "table trace loop-carried PHIs")
      check(nsload >= 2, "table trace typed SLOAD count")
      check(nsload_tab >= 1, "table trace SLOAD IRT_TAB")
      check(nsload_num >= 1, "table trace SLOAD IRT_NUM")
      check(nfload_tab >= 1, "table trace metatable FLOAD TAB_META guard")
      check(naref >= 1 or nload >= 1, "table trace AREF/HREF/ALOAD/HLOAD")
      check(nabc >= 1, "table trace ABC/bounds guard")
      check(nadd >= 1, "table trace numeric ADD")
      check(ncmp >= 1, "table trace comparison guard")
      check(nconv >= 0, "table trace conversion field observed")
      local mc = ju.tracemc(trace)
      check(type(mc) == "string" and #mc > 0, "non-empty table mcode")

      local table_pcs, nexi = {}, 0
      for pc = 0, #orig_bc - 1 do
        local op = bit.band(orig_bc[pc + 1], 0xff)
        if op == 56 or op == 57 or op == 58 then
          table_pcs[#table_pcs + 1] = pc
        end
      end
      check(#table_pcs >= 3, "located TGET table source PCs")
      local snap_pos = {}
      local snaps = 0
      for sn = 0, ti.nexit - 1 do
        local s, pos = ju.tracesnap(trace, sn, true)
        if type(s) == "table" then
          snaps = snaps + 1
          check(type(pos) == "number" and pos >= 0 and pos < #orig_bc,
                "table snapshot PC in bytecode range")
          check(type(s[0]) == "number", "table snapshot ref field")
          check(type(s[1]) == "number" and s[1] >= 1 and s[1] <= 255,
                "table snapshot slot count field")
          snap_pos[pos] = true
          if nexi == 0 and pos == loop_pc + 1 then nexi = 1 end
        end
      end
      check(snaps >= 3, "multiple valid table snapshots")
      check(nexi == 1, "table loop-entry snapshot present")
      check(snap_pos[loop_pc] ~= true,
            "no table snapshot at patched loop PC")
      for _, pc in ipairs(table_pcs) do
        check(snap_pos[pc] == true,
              "table snapshot at TGET pc " .. tostring(pc))
      end
    end
    check(string.dump(f) == orig_dump, "table dump stable after trace build")

    -- Repeated guard exits must not create side traces or spin.
    local js_exit = xi.jit.stats()
    for k = 1, 500 do
      if w({ x = 10, [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5 }, 0) ~= 0 then
        check(false, "table zero-trip result")
        break
      end
    end
    eq(xi.jit.stats().trace_built, js_exit.trace_built,
       "table zero-trip exits do not build XI traces")
    eq(ju.funcinfo(f).trace, trace, "table root trace remains attached")
    local ti_exit = ju.traceinfo(trace)
    check(type(ti_exit) == "table" and ti_exit.linktype == "loop" and
          ti_exit.link == trace,
          "table zero-trip root trace remains loop-linked")
  else
    eq(trace, 0, "-joff table trace zero")
    for k = 1, 120 do
      if w(TRACE_T, 5) ~= 75 then check(false, "-joff table warm") break end
    end
    eq(xi.jit.stats().trace_built, 0, "-joff table no trace built")
    eq(xi.jit.stats().trace_aborts, 0, "-joff table no trace aborts")
    eq(ju.funcinfo(f).trace, 0, "-joff table trace zero after warm")
  end
end

-- ---------------------------------------------------------------------------
-- Differential table semantics and numeric ops/comparisons
-- ---------------------------------------------------------------------------
do
  local function compile_plain(label, src)
    local f = fresh(src)
    local w, err = xi.jit.compile(f)
    check(w ~= nil and err == nil, label .. " compile: " .. tostring(err))
    return f, w
  end
  jitmod.off(compile_plain)

  local function warm_then_diff(label, src, warmargs, tests)
    local f, w = compile_plain(label, src)
    if not w then return end
    local ok = true
    for k = 1, 140 do
      local p = pack(pcall(w, unpack_fn(warmargs, 1, warmargs.n)))
      if not p[1] then ok = false break end
    end
    check(ok, label .. " warm")
    if jit_on then
      check(ju.funcinfo(f).trace > 0, label .. " trace built")
    else
      eq(ju.funcinfo(f).trace, 0, label .. " -joff trace zero")
    end
    for _, args in ipairs(tests) do
      same_result(label, w, fresh(src), args)
    end
  end
  jitmod.off(warm_then_diff)

  local src_tgetv = [[return function(t,n)
    local i = 1
    local s = 0
    while i <= n do s = s + t[i] i = i + 1 end
    return s
  end]]
  local arr = { 1, 2, 3, 4, 5 }
  local hash = { [1] = 1.5, [2] = -2.5, [3] = 0, [1000] = 7 }
  warm_then_diff("d_tgetv", src_tgetv, A(arr, 5), {
    A(arr, 5), A(arr, 0), A(arr, 3), A(hash, 1), A(hash, 3),
    A({ [1] = "2", [2] = 3, [3] = 4 }, 3),
    A({}, 2), A(arr, "3"), A(arr, true), A(nil, 2)
  })

  local src_tgetv_frac = [[return function(t,n)
    local i = 0
    local s = 0
    while i < n do s = s + t[i] i = i + 0.5 end
    return s
  end]]
  local frac = { [0] = 1, [0.5] = 2, [1] = 3, [1.5] = 4, [2] = 5 }
  warm_then_diff("d_tgetv_frac", src_tgetv_frac, A(frac, 2.5), {
    A(frac, 2.5), A(frac, 0), A(frac, 1.5),
    A({ [0] = 1, [0.5] = "x" }, 1),
    A({ [0] = -0.0, [0.5] = 2 }, 1)
  })

  local src_tgets = [[return function(t,n)
    local i = 0
    local s = 0
    while i < n do s = s + t.x + t.y i = i + 1 end
    return s
  end]]
  local hfield = { x = 2, y = 3 }
  warm_then_diff("d_tgets", src_tgets, A(hfield, 4), {
    A(hfield, 4), A(hfield, 0), A({ x = -1, y = 1 }, 3),
    A({ x = 10 }, 2), A({ y = 5 }, 2),
    A({ x = "1", y = 2 }, 2), A({ x = true, y = 2 }, 2),
    A({ x = 1, y = {} }, 2), A(nil, 2), A({ x = 1, y = 2 }, "2")
  })

  local src_tgetb = [[return function(t,n)
    local i = 0
    local s = 0
    while i < n do s = s + t[0] + t[1] + t[255] i = i + 1 end
    return s
  end]]
  local tbyte = { [0] = 1, [1] = 2, [255] = 3 }
  warm_then_diff("d_tgetb", src_tgetb, A(tbyte, 3), {
    A(tbyte, 3), A(tbyte, 0), A({ [0] = 1, [1] = 2 }, 2),
    A({ [0] = "1", [1] = 2, [255] = 3 }, 1),
    A({ [0] = 1, [1] = 2, [255] = nil }, 1)
  })

  local src_paramkey = [[return function(t,n,k)
    local i = 0
    local s = 0
    while i < n do s = s + t[k] i = i + 1 end
    return s
  end]]
  local tkey = { [1] = 2, [2] = 3, [1.5] = 4, x = 5 }
  warm_then_diff("d_key_param", src_paramkey, A(tkey, 2, 2), {
    A(tkey, 2, 2), A(tkey, 2, 1), A(tkey, 2, 0), A(tkey, 2, -0.0),
    A(tkey, 2, 1.5), A(tkey, 2, "x"), A(tkey, 2, true),
    A({ x = "7" }, 2, "x"), A(tkey, 2, nil), A(tkey, 2, 0/0)
  })

  local src_arith = {
    { "add", [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t.x i=i+1 end return s end]], 0, 15 },
    { "sub", [[return function(t,n) local i=0 local s=10
      while i<n do s=s-t.x i=i+1 end return s end]], 10, -5 },
    { "mul", [[return function(t,n) local i=0 local s=1
      while i<n do s=s*t.x i=i+1 end return s end]], 1, 243 },
    { "div", [[return function(t,n) local i=0 local s=1
      while i<n do s=s/t.x i=i+1 end return s end]], 1, 1/243 },
    { "mod", [[return function(t,n) local i=0 local s=10
      while i<n do s=s%t.x i=i+1 end return s end]], 10, 1 },
    { "unm", [[return function(t,n) local i=0 local s=0
      while i<n do s=s+(-t.x) i=i+1 end return s end]], 0, -15 },
  }
  for _, c in ipairs(src_arith) do
    local vals = { 3, 0, -0.0, 1.5, -2.5, math.huge, -math.huge, 0/0 }
    local tests = {}
    for _, v in ipairs(vals) do tests[#tests + 1] = A({ x = v }, 5) end
    tests[#tests + 1] = A({ x = "3" }, 5)
    warm_then_diff("d_" .. c[1], c[2], A({ x = 3 }, 5), tests)
  end

  local compare_srcs = {
    { "lt", [[return function(t,n) local i=0 local s=0
      while i < t.n do s=s+i i=i+1 end return s end]] },
    { "le", [[return function(t,n) local i=0 local s=0
      while i <= t.n do s=s+i i=i+1 end return s end]] },
    { "gt", [[return function(t,n) local i=0 local s=0
      while t.n > i do s=s+i i=i+1 end return s end]] },
    { "ge", [[return function(t,n) local i=0 local s=0
      while t.n >= i do s=s+i i=i+1 end return s end]] },
  }
  for _, c in ipairs(compare_srcs) do
    local tests = {}
    for _, v in ipairs({ 5, 0, 3.5, -1, -math.huge, 0/0, "5", true, nil }) do
      tests[#tests + 1] = A({ n = v }, 5)
    end
    warm_then_diff("d_compare_" .. c[1], c[2], A({ n = 5 }, 5), tests)
  end
end

-- ---------------------------------------------------------------------------
-- Metatable guard/deopt exactness, table morphs, hooks and progress
-- ---------------------------------------------------------------------------
do
  local src = [[return function(t,n)
    local i = 0
    local s = 0
    while i < n do s = s + t.x + t[1] i = i + 1 end
    return s
  end]]
  local t = { x = 2, [1] = 3 }
  local f = fresh(src)
  local w = assert(xi.jit.compile(f))
  for k = 1, 200 do assert(w(t, 5) == 25) end
  local trace = ju.funcinfo(f).trace
  if jit_on then check(trace > 0, "meta deopt trace built") end
  local js0 = xi.jit.stats()
  local mm, mmnew = 0, 0
  local mm_index = function(tt, k) mm = mm + 1 return 7 end
  local mm_newindex = function(tt, k, v) mmnew = mmnew + 1 rawset(tt, k, v) end
  jitmod.off(mm_index)
  jitmod.off(mm_newindex)
  setmetatable(t, { __index = mm_index, __newindex = mm_newindex })
  -- Existing keys still return raw values; the meta guard exits safely.
  local nochange_mm = mm
  eq(w(t, 5), 25, "meta guard nochange raw result")
  eq(mm - nochange_mm, 0, "meta guard nochange no metamethod")
  same_result("meta guard nochange differential", w, fresh(src), A(t, 5))
  -- Missing string key now goes through __index exactly once per iteration.
  t.x = nil
  local before = mm
  local got = capture(w, A(t, 5))
  local mm_delta = mm - before
  eq(got, "true|50", "meta guard missing key result")
  eq(mm_delta, 5, "meta guard __index invoked exactly once per read")
  eq(mmnew, 0, "meta guard __newindex never invoked on read")
  same_result("meta fallback differential", w, fresh(src), A(t, 5))
  if jit_on then
    eq(xi.jit.stats().trace_built, js0.trace_built,
       "meta guard exits build no new XI traces")
    eq(ju.funcinfo(f).trace, trace, "meta guard root trace remains")
    local ti_meta = ju.traceinfo(trace)
    check(type(ti_meta) == "table" and ti_meta.linktype == "loop" and
          ti_meta.link == trace,
          "meta guard root trace remains loop-linked")
  end

  -- Line hooks and interpreter frame/PC resume are exact across exits.
  local lines = 0
  local linehook = function() lines = lines + 1 end
  jitmod.off(linehook)
  debug.sethook(linehook, "l")
  local okh, rh = pcall(w, t, 5)
  debug.sethook()
  check(okh and rh == 50, "meta exit line-hook result")
  check(lines > 0, "line hook resumes after guard exit")

  -- Repeated exits make progress and never create side traces.
  local built_before = xi.jit.stats().trace_built
  local okrep = true
  for k = 1, 500 do
    if w(t, 5) ~= 50 then okrep = false break end
  end
  check(okrep, "repeated meta exits progress")
  eq(xi.jit.stats().trace_built, built_before,
     "repeated meta exits build no XI traces")
  if jit_on then
    eq(ju.funcinfo(f).trace, trace, "meta trace survives repeats")
    local ti_rep = ju.traceinfo(trace)
    check(type(ti_rep) == "table" and ti_rep.linktype == "loop" and
          ti_rep.link == trace,
          "meta root trace remains loop-linked after repeats")
  end

  -- Table shape/value type mutations on a traced plain table: HLOAD/ABC/
  -- HREF guards exit and bytecode remains the exact oracle.
  local t2 = { [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, x = 10 }
  local fs = fresh(TRACE_SRC)
  local ws = assert(xi.jit.compile(fs))
  for k = 1, 160 do assert(ws(t2, 5) == 75) end
  if jit_on then check(ju.funcinfo(fs).trace > 0, "morph trace built") end
  local t2trace = ju.funcinfo(fs).trace
  local b0 = xi.jit.stats().trace_built
  local c1 = { [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, x = 10 }
  c1[2] = 30
  check(ws(c1, 5) == 75 - 3 + 30, "morph numeric value exact")
  same_result("morph numeric differential", ws, fresh(TRACE_SRC), A(c1, 5))
  c1[2] = "bad"
  same_result("morph string value error", ws, fresh(TRACE_SRC), A(c1, 5))
  c1[2] = nil
  same_result("morph nil value error", ws, fresh(TRACE_SRC), A(c1, 5))
  c1[2] = 30
  c1.x = nil
  same_result("morph missing field error", ws, fresh(TRACE_SRC), A(c1, 5))
  c1.x = 10
  -- Rebuild shape (array -> hash-heavy) and repeat completed loops with exits.
  local hash = { x = 10 }
  for i = 0, 4 do hash[i] = i + 1 end
  check(ws(hash, 5) == 75, "morph hash shape result")
  for k = 1, 200 do
    if ws(c1, 5) ~= 102 then check(false, "morph repeated exit progress") break end
  end
  eq(xi.jit.stats().trace_built, b0, "morph exits build no XI traces")
  if jit_on then
    eq(ju.funcinfo(fs).trace, t2trace, "morph root trace remains")
    local ti_morph = ju.traceinfo(t2trace)
    check(type(ti_morph) == "table" and ti_morph.linktype == "loop" and
          ti_morph.link == t2trace,
          "morph root trace remains loop-linked after exits")
  end

  -- Initial metatable: raw-read domain is rejected at build, interpreter
  -- invokes __index once per missing read and yields exact results.
  local mcount = 0
  local mt_index = function(tt, k) mcount = mcount + 1 return 3 end
  jitmod.off(mt_index)
  local mt = { __index = mt_index }
  local sparse = setmetatable({ [0] = 1, [2] = 3, [4] = 5 }, mt)
  local mf = fresh([[return function(t,n) local i=0 local r=0
    while i<n do r=r+t[i] i=i+1 end return r end]])
  local mw = assert(xi.jit.compile(mf))
  local js_m0 = xi.jit.stats()
  local mm_before = mcount
  for k = 1, 140 do
    local p = pack(pcall(mw, sparse, 5))
    if not p[1] or p[2] ~= 15 then check(false, "initial meta result") break end
  end
  if jit_on then
    eq(ju.funcinfo(mf).trace, 0, "initial meta builds no trace")
    check(xi.jit.stats().trace_aborts > js_m0.trace_aborts,
          "initial meta aborts counted")
    eq(xi.jit.stats().trace_built, js_m0.trace_built,
          "initial meta builds no trace stat")
  else
    eq(ju.funcinfo(mf).trace, 0, "-joff initial meta trace zero")
    eq(xi.jit.stats().trace_aborts, js_m0.trace_aborts,
       "-joff initial meta aborts zero")
  end
  same_result("initial meta differential", mw, fresh([[return function(t,n)
    local i=0 local r=0 while i<n do r=r+t[i] i=i+1 end return r end]]),
    A(sparse, 5))
  local after = mcount - mm_before
  check(after >= 140 * 2, "initial meta __index invoked during warmup")
end

-- ---------------------------------------------------------------------------
-- Clean trace-build aborts for nonnumeric loaded values (no side effects)
-- ---------------------------------------------------------------------------
do
  xi.jit.statsreset()
  local src = [[return function(t,n)
    local i = 0
    local s = 0
    while i < n do
      local ignored = t.bad
      s = s + i
      i = i + 1
    end
    return s
  end]]
  local f = fresh(src)
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, "dead table load accepted compile: " .. tostring(err))
  if w then
    local ok = true
    for k = 1, 140 do
      if w({ bad = (k % 2 == 0) and "str" or nil }, 5) ~= 10 then
        ok = false break
      end
    end
    check(ok, "dead table load interpreter result")
    local js = xi.jit.stats()
    local tr = ju.funcinfo(f).trace
    eq(tr, 0, "nonnumeric build abort leaves no trace")
    if jit_on then
      check(js.trace_aborts > 0, "nonnumeric build abort counted")
      eq(js.trace_built, 0, "nonnumeric build abort no trace_built")
    else
      eq(js.trace_aborts, 0, "-joff nonnumeric abort zero")
      eq(js.trace_built, 0, "-joff nonnumeric trace_built zero")
    end
    same_result("dead table load differential", w, fresh(src),
                A({ bad = "str" }, 5))
  end
end

-- ---------------------------------------------------------------------------
-- Serialization/preload: v4 format 2 table-loop sidecar, stable dump,
-- forged metadata/constant/defslot/eligibility rejection, line mut accepted
-- ---------------------------------------------------------------------------
do
  local function u32le(v)
    local b = {}
    for i = 0, 3 do
      b[#b + 1] = string.char(bit.band(bit.rshift(v, i * 8), 0xff))
    end
    return table.concat(b)
  end
  jitmod.off(u32le)
  local function get_u32(s, off)
    local a, b, c, d = string.byte(s, off + 1, off + 4)
    return a + b * 256 + c * 65536 + d * 16777216
  end
  jitmod.off(get_u32)
  local function put_u32(s, off, v)
    return s:sub(1, off) .. u32le(v) .. s:sub(off + 5)
  end
  jitmod.off(put_u32)
  local function crc32(s)
    local crc = 0xffffffff
    for i = 1, #s do
      crc = bit.bxor(crc, string.byte(s, i))
      for _ = 1, 8 do
        local lsb = bit.band(crc, 1)
        crc = bit.rshift(crc, 1)
        if lsb ~= 0 then crc = bit.bxor(crc, 0xedb88320) end
      end
    end
    return bit.bxor(crc, 0xffffffff)
  end
  local function fix_crc(blob)
    local payload = blob:sub(49)
    return put_u32(blob, 16, crc32(payload))
  end
  jitmod.off(crc32)
  jitmod.off(fix_crc)
  local function preload_reject(f, blob, label)
    local ok, perr = xi.preload(f, blob)
    check(ok == nil, "preload reject " .. label)
    check(type(perr) == "string" and #perr > 0,
          "preload reject error string " .. label)
    return perr
  end
  jitmod.off(preload_reject)

  local code = TRACE_SRC
  local srcf = fresh(code)
  local blob = assert(xi.dump(srcf))
  eq(blob:sub(1, 4), "XIB1", "table blob magic")
  eq(get_u32(blob, 4), 2, "table blob XIB1 format 2")
  eq(get_u32(blob, 8), 4, "table blob LXIR version 4")
  eq(get_u32(blob, 36), 0, "table blob serialized flags zero")
  local blob2 = assert(xi.dump(fresh(code)))
  eq(blob, blob2, "table blob deterministic across fresh protos")
  eq(assert(xi.dump(srcf)), blob, "table blob repeated dump stable")

  local m2before = m2stats_copy()
  local pf = fresh(code)
  eq(xi.preload(pf, blob), true, "table preload fresh proto")
  local same, why = m2stats_equal(m2stats_copy(), m2before)
  check(same, "table preload leaves M2 stats untouched" ..
               (why and (" (" .. why .. ")") or ""))
  local pw = assert(xi.jit.compile(pf))
  check(pw(TRACE_T, 5) == 75, "preloaded table JIT wrapper result")
  for k = 1, 180 do assert(pw(TRACE_T, 5) == 75) end
  if jit_on then
    check(ju.funcinfo(pf).trace > 0, "preloaded table trace built")
  else
    eq(ju.funcinfo(pf).trace, 0, "-joff preloaded table trace zero")
  end
  eq(assert(xi.dump(pf)), blob, "JIT-patched table dump stable")
  local pg = fresh(code)
  eq(xi.preload(pg, blob), true, "table preload second fresh proto")
  local m2w = assert(xi.compile(pg))
  eq(m2w(TRACE_T, 5), 75, "preloaded table M2 wrapper result")

  -- Debug line metadata mutation remains accepted (not executable IR).
  local nb = get_u32(blob, 48 + 4)
  local ni = get_u32(blob, 48 + 8)
  local np = get_u32(blob, 48 + 12)
  local na = get_u32(blob, 48 + 16)
  local npr = get_u32(blob, 48 + 20)
  local nc = get_u32(blob, 48 + 24)
  local ndefs = get_u32(blob, 48 + 28)
  local nop = get_u32(blob, 48 + 32)
  local nds = get_u32(blob, 48 + 36)
  local numparams = get_u32(blob, 28)
  local ioff = 48 + 44 + nb * 44
  local coff = 44 + nb * 44 + ni * 28 + np * 16 + na * 4 + npr * 4
  local doff = coff + nc * 16 + nop * 4 + numparams
  eq(nds, ndefs, "table blob defslots count equals defs")
  local line_blob = fix_crc(put_u32(blob, ioff + 24, 0x7fffffff))
  local lf = fresh(code)
  eq(xi.preload(lf, line_blob), true, "table line metadata mutation accepted")
  local lw = assert(xi.jit.compile(lf))
  check(lw(TRACE_T, 5) == 75, "line-mutated table wrapper result")

  -- Forged serialized eligibility flags reject in the header.
  local ff = fresh(code)
  local err = preload_reject(ff, put_u32(blob, 36, 1),
                             "forged eligibility flags")
  check(string.find(err, "flags", 1, true) ~= nil,
        "forged eligibility flags error mentions flags")

  -- Forged parameter guard metadata rejects via independent recomputation.
  local gf = fresh(code)
  local param_off = doff - numparams
  local function put_u8(s, off, v)
    return s:sub(1, off) .. string.char(v) .. s:sub(off + 2)
  end
  jitmod.off(put_u8)
  local req = string.byte(blob, 48 + param_off + 1)
  local badreq = (req + 1) % 8
  local req_blob = fix_crc(put_u8(blob, 48 + param_off, badreq))
  local rerr = preload_reject(gf, req_blob, "forged param guard metadata")
  check(string.find(rerr, "parameter", 1, true) ~= nil,
        "forged param guard error mentions parameter")

  -- Forged defslot payload rejects verification or provenance.
  local df = fresh(code)
  local dslot = get_u32(blob, 48 + doff)
  local ds_blob = fix_crc(put_u32(blob, 48 + doff, dslot + 17))
  local derr = preload_reject(df, ds_blob, "forged defslot metadata")
  check(type(derr) == "string" and #derr > 0, "forged defslot error readable")

  -- Forged constant instruction index rejects provenance/verification.
  local nums = {}
  local found_const = false
  for i = 0, ni - 1 do
    local io = ioff + i * 28
    if get_u32(blob, io) == 1 then
      local imm = get_u32(blob, io + 16)
      if imm < nc and get_u32(blob, 48 + coff + imm * 16) == 3 then
        nums[#nums + 1] = { off = io + 16, imm = imm }
      end
    end
  end
  check(#nums >= 1, "located table-loop CONST NUM instruction")
  if #nums >= 1 then
    local alt = 0
    for i = 0, nc - 1 do
      if i ~= nums[1].imm and get_u32(blob, 48 + coff + i * 16) == 3 then
        alt = i
        break
      end
    end
    if alt ~= 0 or (nums[1].imm ~= 0 and get_u32(blob, 48 + coff) == 3) then
      local cf = fresh(code)
      local const_blob = fix_crc(put_u32(blob, nums[1].off, alt))
      local cerr = preload_reject(cf, const_blob, "forged CONST index")
      check(type(cerr) == "string" and #cerr > 0,
            "forged CONST error readable")
    end
  end

  -- Failed preloads leave the target reusable and untouched.
  local tf = fresh(code)
  eq(xi.preload(tf, blob), true, "failed-preload target clean preload")
  local tw = assert(xi.jit.compile(tf))
  check(tw(TRACE_T, 5) == 75, "failed-preload target wrapper result")
end

-- ---------------------------------------------------------------------------
-- Lifecycle, GC, deep/wide frames, -joff
-- ---------------------------------------------------------------------------
do
  local src = TRACE_SRC
  local t = TRACE_T
  xi.jit.statsreset()
  local f = fresh(src)
  local w = assert(xi.jit.compile(f))
  for k = 1, 200 do assert(w(t, 5) == 75) end
  local orig_dump = string.dump(f)
  if jit_on then
    local tr = ju.funcinfo(f).trace
    check(tr > 0, "lifecycle initial table trace")
    local built = xi.jit.stats().trace_built
    jitmod.flush(f)
    eq(ju.funcinfo(f).trace, 0, "jit.flush clears table trace")
    check(w(t, 5) == 75, "jit.flush wrapper result")
    for k = 1, 200 do assert(w(t, 5) == 75) end
    check(ju.funcinfo(f).trace > 0, "jit.flush rebuilds table trace")
    check(xi.jit.stats().trace_built > built, "jit.flush rebuild counted")

    jitmod.off(f)
    eq(ju.funcinfo(f).nojit, true, "jit.off table nojit")
    eq(ju.funcinfo(f).trace, 0, "jit.off clears table trace")
    local built2 = xi.jit.stats().trace_built
    for k = 1, 120 do assert(w(t, 5) == 75) end
    eq(ju.funcinfo(f).trace, 0, "no table trace while jit.off")
    eq(xi.jit.stats().trace_built, built2, "no table build while jit.off")
    jitmod.on(f)
    for k = 1, 200 do assert(w(t, 5) == 75) end
    check(ju.funcinfo(f).trace > 0, "jit.on rebuilds table trace")

    collectgarbage("collect")
    collectgarbage("collect")
    check(w(t, 5) == 75, "GC table wrapper result")
    check(ju.funcinfo(f).trace > 0, "GC retains table trace")

    local weak = setmetatable({ [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, x = 10 },
                              { __mode = "v" })
    for k = 1, 160 do assert(w(weak, 5) == 75) end
    collectgarbage("collect")
    collectgarbage("collect")
    check(w(weak, 5) == 75, "weak table numeric GC result")

    local d = string.dump(f)
    local g = assert(loadstring(d))
    local wg = assert(xi.jit.compile(g))
    for k = 1, 180 do assert(wg(t, 5) == 75) end
    check(ju.funcinfo(g).trace > 0, "dumped table trace built")
    check(string.dump(g) == d, "dumped table dump stable")

    local function deep(n)
      if n <= 0 then return w(t, 2) end
      return deep(n - 1) + 0
    end
    jitmod.off(deep)
    eq(deep(70), 27, "deep stack table wrapper result")

    local decl = { "return function(t,n)" }
    for i = 1, 180 do decl[#decl + 1] = "local v" .. i .. "=" .. i end
    decl[#decl + 1] = [[
      local i=0 local s=0
      while i<n do s=s+t.x+t[1]+t[i] i=i+1 end
      return s+v180 end
    ]]
    local wide_src = table.concat(decl, "\n")
    local wf = fresh(wide_src)
    local ww, we = xi.jit.compile(wf)
    check(ww ~= nil, "near-limit table frame compile: " .. tostring(we))
    if ww then
      for k = 1, 180 do assert(ww(t, 5) == 75 + 180) end
      check(ju.funcinfo(wf).trace > 0, "near-limit table frame trace built")
      same_result("near-limit table frame result", ww, fresh(wide_src), A(t, 5))
    end
  else
    eq(ju.funcinfo(f).trace, 0, "-joff lifecycle table trace zero")
    eq(xi.jit.stats().trace_built, 0, "-joff lifecycle table built zero")
    for k = 1, 120 do assert(w(t, 5) == 75) end
    eq(xi.jit.stats().trace_built, 0, "-joff lifecycle table no build")
    eq(xi.jit.stats().trace_aborts, 0, "-joff lifecycle table no aborts")
    eq(ju.funcinfo(f).trace, 0, "-joff lifecycle table trace zero after")
    collectgarbage("collect")
    eq(w(t, 5), 75, "-joff GC table wrapper result")
    local d = string.dump(f)
    check(d == orig_dump, "-joff table dump stable")
    local g = assert(loadstring(d))
    local wg = assert(xi.jit.compile(g))
    eq(wg(t, 5), 75, "-joff dumped table wrapper result")
    check(string.dump(g) == d, "-joff dumped table dump stable")
    eq(ju.funcinfo(g).trace, 0, "-joff dumped table no trace")
  end
end

do
  check(xi._verify_selftest() == true, "final M4 verifier selftest")
  jitstats_shape("final")
end

if failures == 0 then
  print("PASS xi_ssa_m4")
  os.exit(0)
else
  print("FAIL xi_ssa_m4 checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
