-- v3/selfhost/bench.lua
-- Serial benchmark driver: host LuaJIT (JIT and -joff register bytecode
-- interpreter) vs self-hosted SSA IR interpreter. Benchmarks: recursive fib,
-- numeric loop, table/array loop. Each child runs one workload serially; the
-- driver spawns them one at a time (no parallel runs).
--
-- Usage:
--   luajit v3/selfhost/bench.lua [--stats]
--   luajit v3/selfhost/bench.lua --child ssa fib 22 1 --stats
-- Driver checks that all four modes produce identical benchmark values and
-- prints dynamic/static PHI, phi_exec, frame, call, and instruction stats.
--
-- Reported per-unit time is total_time / reps. Warmup calls run before the
-- timed run so default LuaJIT can JIT-compile the host workload / VM loop;
-- -joff runs the register bytecode interpreter. Ratios are SSA / baseline.

local function script_base()
  local a0 = arg and arg[0] or "bench.lua"
  local last = nil
  for i = 1, #a0 do
    if string.sub(a0, i, i) == "/" then last = i end
  end
  if not last then return "." end
  if last == 1 then return "/" end
  return string.sub(a0, 1, last - 1)
end

local function read_file(path)
  local f, err = io.open(path, "rb")
  if not f then error("cannot open " .. path .. ": " .. tostring(err)) end
  local s = f:read("*a")
  f:close()
  return s
end

local function shell_quote(s)
  return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

local BENCH_SRC = {
  fib = [[
local n, reps = ...
local function fib(x)
  if x < 2 then return x end
  return fib(x - 1) + fib(x - 2)
end
local v
for r = 1, reps do v = fib(n) end
return v
]],
  numloop = [[
local n, reps = ...
local v = 0
for r = 1, reps do
  local s = 0
  for i = 1, n do
    s = s + (i % 7)
    if s > 1000000 then s = s - 1000000 end
  end
  v = s
end
return v
]],
  tableloop = [[
local n, reps = ...
local v = 0
for r = 1, reps do
  local t = {}
  for i = 1, n do t[i] = i * 3 end
  local s = 0
  for i = 1, n do
    s = s + t[i]
    if s > 1000000 then s = s - 1000000 end
  end
  v = s
end
return v
]],
}

local SPECS = {
  { name = "fib", n = 22, warm_n = 10,
    reps = { host_jit = 200, host_off = 200, ssa_jit = 2, ssa_off = 2 } },
  { name = "numloop", n = 100000, warm_n = 1000,
    reps = { host_jit = 200, host_off = 200, ssa_jit = 2, ssa_off = 2 } },
  { name = "tableloop", n = 20000, warm_n = 1000,
    reps = { host_jit = 300, host_off = 200, ssa_jit = 4, ssa_off = 4 } },
}

local function static_stats(proto, acc)
  acc.protos = acc.protos + 1
  acc.consts = acc.consts + (proto.nconst or 0)
  acc.values = acc.values + (proto.nvalues or 0)
  acc.blocks = acc.blocks + #proto.blocks
  for i = 1, #proto.blocks do
    local b = proto.blocks[i]
    acc.phis = acc.phis + #b.phis
    acc.instrs = acc.instrs + #b.instrs
  end
  for i = 1, #proto.protos do
    static_stats(proto.protos[i], acc)
  end
  return acc
end

local function run_child()
  local engine = arg[2]
  local bench = arg[3]
  local n = tonumber(arg[4]) or 1
  local reps = tonumber(arg[5]) or 1
  local stats_flag = false
  for i = 6, #arg do
    if arg[i] == "--stats" then stats_flag = true end
  end
  local src = BENCH_SRC[bench]
  if src == nil then error("unknown benchmark: " .. tostring(bench)) end
  local base = script_base()
  if engine == "host" then
    local fn = loadstring(src, "=" .. bench .. ".lua")
    fn(n, 1)
    local t0 = os.clock()
    local v = fn(n, reps)
    local dt = os.clock() - t0
    print(string.format("RESULT value=%s time=%.6f reps=%d", tostring(v), dt, reps))
  elseif engine == "ssa" then
    local opsmod = (loadfile(base .. "/opcodes.lua"))()
    local compiler = (loadfile(base .. "/compiler.lua"))()
    local ir = (loadfile(base .. "/ir.lua"))()
    local vmmod = (loadfile(base .. "/vm.lua"))()
    local libmod = (loadfile(base .. "/lib.lua"))()
    local vm = vmmod.new(libmod, opsmod)
    local t_compile0 = os.clock()
    local proto = compiler.compile(src, bench .. ".lua", opsmod.O)
    local dt_compile = os.clock() - t_compile0
    local okv, errv = ir.verify(proto, opsmod)
    if not okv then error("IR verify failed: " .. tostring(errv)) end
    -- Warmup with a smaller n so the host JIT can compile the VM loop.
    local warm_n = (bench == "fib") and 10 or 1000
    vm:call_proto(proto, { n = 2, [1] = warm_n, [2] = 1 })
    local stats = nil
    if stats_flag then
      stats = {
        instr = 0, blocks = 0, phi_blocks = 0, phi_exec = 0,
        calls = 0, vm_calls = 0, host_calls = 0, frames = 0, returns = 0,
      }
      vm.stats = stats
    end
    local t0 = os.clock()
    local res = vm:call_proto(proto, { n = 2, [1] = n, [2] = reps })
    local dt = os.clock() - t0
    vm.stats = nil
    local v = res[1]
    print(string.format("RESULT value=%s time=%.6f reps=%d compile=%.6f",
                        tostring(v), dt, reps, dt_compile))
    if stats_flag then
      local st = static_stats(proto, {
        protos = 0, consts = 0, values = 0, blocks = 0, phis = 0, instrs = 0,
      })
      print(string.format(
        "STATS instr=%d blocks=%d phi_blocks=%d phi_exec=%d calls=%d vm_calls=%d host_calls=%d frames=%d returns=%d static_blocks=%d static_instrs=%d static_phis=%d static_values=%d static_consts=%d static_protos=%d",
        stats.instr, stats.blocks, stats.phi_blocks, stats.phi_exec,
        stats.calls, stats.vm_calls, stats.host_calls, stats.frames, stats.returns,
        st.blocks, st.instrs, st.phis, st.values, st.consts, st.protos))
    end
  else
    error("unknown child engine: " .. tostring(engine))
  end
end

local function parse_kv(line)
  local t = {}
  local k, v = string.match(line, "RESULT (.+)")
  if not k then return t end
  for key, val in string.gmatch(k, "([%a_]+)=([^%s]+)") do
    t[key] = val
  end
  return t
end

local function parse_stats(line)
  local t = {}
  for key, val in string.gmatch(line, "([%a_]+)=([^%s]+)") do
    t[key] = tonumber(val)
  end
  return t
end

local function run_driver()
  local exe = arg[-1] or "luajit"
  local script = arg[0] or "bench.lua"
  local base = script_base()
  local rows = {}
  local stats = {}

  local function run_one(spec, mode)
    local bench = spec.name
    local engine
    local flags
    if mode == "host_jit" then engine = "host"; flags = ""
    elseif mode == "host_off" then engine = "host"; flags = "-joff "
    elseif mode == "ssa_jit" then engine = "ssa"; flags = ""
    else engine = "ssa"; flags = "-joff " end
    local reps = spec.reps[mode]
    local cmd = shell_quote(exe) .. " " .. flags .. shell_quote(script) ..
      " --child " .. engine .. " " .. bench .. " " .. tostring(spec.n) ..
      " " .. tostring(reps) .. " 2>/dev/null"
    local p = io.popen(cmd, "r")
    if not p then error("popen failed: " .. cmd) end
    local out = p:read("*a")
    p:close()
    local line = string.match(out, "RESULT[^\n]*")
    if not line then error("child failed: " .. cmd .. " output=" .. out) end
    local kv = parse_kv(line)
    local value = tonumber(kv.value)
    local total = tonumber(kv.time)
    local per = total / reps
    return {
      bench = bench, n = spec.n, mode = mode, reps = reps,
      value = value, total = total, per = per,
      compile = tonumber(kv.compile or 0),
    }
  end

  local function run_stats(spec)
    local cmd = shell_quote(exe) .. " " .. shell_quote(script) ..
      " --child ssa " .. spec.name .. " " .. tostring(spec.n) ..
      " 1 --stats 2>/dev/null"
    local p = io.popen(cmd, "r")
    if not p then error("popen failed: " .. cmd) end
    local out = p:read("*a")
    p:close()
    local line = string.match(out, "STATS[^\n]*")
    if not line then error("stats child failed: " .. cmd .. " output=" .. out) end
    return parse_stats(line)
  end

  local modes = { "host_jit", "host_off", "ssa_jit", "ssa_off" }
  for i = 2, #arg do
    if arg[i] ~= "--stats" then
      error("unknown driver argument: " .. tostring(arg[i]))
    end
  end
  for si = 1, #SPECS do
    local spec = SPECS[si]
    local bench_rows = {}
    for mi = 1, #modes do
      local mode = modes[mi]
      local row = run_one(spec, mode)
      rows[#rows + 1] = row
      bench_rows[mi] = row
      print(string.format(
        "benchmark=%-9s n=%-6d mode=%-8s reps=%-4d value=%-8s total=%.6fs per_unit=%.9fs",
        row.bench, row.n, row.mode, row.reps, tostring(row.value), row.total, row.per))
    end
    local ref_value = bench_rows[1].value
    if ref_value == nil then
      error("bench " .. spec.name .. " produced nil/non-numeric value")
    end
    for mi = 2, #modes do
      if bench_rows[mi].value ~= ref_value then
        error(string.format(
          "bench %s value mismatch: %s=%s vs %s=%s", spec.name,
          modes[1], tostring(ref_value), modes[mi],
          tostring(bench_rows[mi].value)))
      end
    end
    print(string.format(
      "check     =%-9s all %d modes agree value=%s",
      spec.name, #modes, tostring(ref_value)))
    stats[spec.name] = run_stats(spec)
    local st = stats[spec.name]
    print(string.format(
      "stats     =%-9s n=%-6d per_unit instr=%.1f blocks=%.1f phi_exec=%.2f phi_blocks=%.2f calls=%.2f vm_calls=%.2f host_calls=%.2f frames=%.2f returns=%.2f | static blocks=%d instrs=%d phis=%d values=%d consts=%d protos=%d",
      spec.name, spec.n, st.instr, st.blocks, st.phi_exec, st.phi_blocks,
      st.calls, st.vm_calls, st.host_calls, st.frames, st.returns,
      st.static_blocks, st.static_instrs, st.static_phis,
      st.static_values, st.static_consts, st.static_protos))
  end

  print("")
  print("== SSA slowdown vs baselines (per-unit ratio) ==")
  print(string.format("%-10s %-12s %-12s %-12s %-12s",
                     "bench", "ssa_jit/hostjit", "ssa_jit/hostoff", "ssa_off/hostjit", "ssa_off/hostoff"))
  for si = 1, #SPECS do
    local name = SPECS[si].name
    local by = {}
    for ri = 1, #rows do
      if rows[ri].bench == name then by[rows[ri].mode] = rows[ri] end
    end
    print(string.format("%-10s %-12.1f %-12.1f %-12.1f %-12.1f",
      name,
      by.ssa_jit.per / by.host_jit.per,
      by.ssa_jit.per / by.host_off.per,
      by.ssa_off.per / by.host_jit.per,
      by.ssa_off.per / by.host_off.per))
  end
end

if arg[1] == "--child" then
  local ok, err = pcall(run_child)
  if not ok then
    io.stderr:write("bench child error: " .. tostring(err) .. "\n")
    os.exit(1)
  end
else
  local ok, err = pcall(run_driver)
  if not ok then
    io.stderr:write("bench driver error: " .. tostring(err) .. "\n")
    os.exit(1)
  end
end
