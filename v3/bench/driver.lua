-- LuaJIT v3 x64 benchmark driver (single workload run, TSV output).
--
-- Usage:
--   luajit [-joff] v3/bench/driver.lua <workload.lua> <base|xi_interp|xi_jit>
--          <smoke|timing> [n]
--
-- The driver is deliberately small and process-local:
--   * base     : run the workload function directly (JIT on/off per flags)
--   * xi_interp: xi.compile(fn) wrapper (M2/M1 sidecar interpreter)
--   * xi_jit   : xi.jit.compile(fn) wrapper (M4/M5/M6/M7 XI-built loop trace consumer)
-- It resets available counters before compile/run, verifies the deterministic
-- checksum against M.expected(n), and prints one fixed-schema TSV row (fields
-- 6..45; the shell wrapper prepends workload/mode/repeat/rc/wall_sec).
-- Missing jit.xi / rejected compilation is reported as status=SKIP, never
-- silently downgraded to a successful XI run. Missing optional APIs are -1.

local unpack_fn = unpack or table.unpack

local function sanitize(v)
  local s = tostring(v == nil and "" or v)
  s = s:gsub("[\t\r\n]+", " ")
  s = s:gsub("%s+", "_")
  if #s > 160 then s = s:sub(1, 160) end
  if s == "" then return "none" end
  return s
end

local jit_ok, jitmod = pcall(require, "jit")
if not jit_ok or type(jitmod) ~= "table" then jitmod = nil end

local ju_ok, ju = pcall(require, "jit.util")
if not ju_ok or type(ju) ~= "table" then ju = nil end

local xi_ok, xi = pcall(require, "jit.xi")
if not xi_ok or type(xi) ~= "table" then xi = nil end

local xi_api = xi ~= nil and type(xi.compile) == "function" and
               type(xi.stats) == "function"
local xi_jit_api = xi ~= nil and type(xi.jit) == "table" and
                   type(xi.jit.compile) == "function" and
                   type(xi.jit.stats) == "function"
local jit_stats_api = ju ~= nil and type(ju.stats) == "function"
local vmstats_api = ju ~= nil and type(ju.vmstats) == "function"

-- Disable JIT on the driver's own top-level chunk; workload M.fn is loaded
-- separately and is never intentionally disabled here.
local maininfo = debug.getinfo(1, "f")
if jitmod and type(jitmod.off) == "function" and maininfo and maininfo.func then
  pcall(jitmod.off, maininfo.func)
end

-- High-resolution wall clock via FFI clock_gettime(CLOCK_MONOTONIC) when
-- available; otherwise fall back to os.clock (CPU time) and report the clock
-- source explicitly in the TSV.
local now, clock_source = os.clock, "os_clock"
do
  local ok, ffi = pcall(require, "ffi")
  if ok and ffi then
    local okc = pcall(function()
      ffi.cdef[[
        typedef long x64_bench_time_t;
        struct x64_bench_timespec {
          x64_bench_time_t tv_sec;
          long tv_nsec;
        };
        int clock_gettime(int clk_id, struct x64_bench_timespec *tp);
      ]]
      local ts = ffi.new("struct x64_bench_timespec")
      local CLOCK_MONOTONIC = 1
      now = function()
        if ffi.C.clock_gettime(CLOCK_MONOTONIC, ts) ~= 0 then
          return os.clock()
        end
        return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) * 1e-9
      end
      clock_source = "monotonic_ffi"
    end)
    if not okc then
      now, clock_source = os.clock, "os_clock"
    end
  end
end

local function i_or_na(v)
  if type(v) == "number" and v == v then return string.format("%.0f", v) end
  return "-1"
end

local function sec_or_na(v)
  if type(v) == "number" and v == v then return string.format("%.6f", v) end
  return "-1.000000"
end

local function fmt_val(v)
  if type(v) == "number" and v == v then
    if v == math.floor(v) and math.abs(v) < 1e15 then
      return string.format("%.0f", v)
    end
    return string.format("%.17g", v)
  end
  return sanitize(v)
end

local function get_xi_stats()
  if not xi_api then return nil end
  local ok, s = pcall(xi.stats)
  if ok and type(s) == "table" then return s end
  return nil
end

local function get_xi_jit_stats()
  if not xi_jit_api then return nil end
  local ok, s = pcall(xi.jit.stats)
  if ok and type(s) == "table" then return s end
  return nil
end

local function get_jit_stats()
  if not jit_stats_api then return nil end
  local ok, s = pcall(ju.stats)
  if ok and type(s) == "table" then return s end
  return nil
end

local function get_vm_jit()
  if not vmstats_api then return nil end
  local ok, s = pcall(ju.vmstats, { objects = false })
  if ok and type(s) == "table" and type(s.jit) == "table" then
    return s.jit
  end
  return nil
end

local function reset_stats()
  if xi_api and type(xi.statsreset) == "function" then
    pcall(xi.statsreset)
  end
  if xi_jit_api and type(xi.jit.statsreset) == "function" then
    pcall(xi.jit.statsreset)
  end
  if jit_stats_api and type(ju.statsreset) == "function" then
    pcall(ju.statsreset)
  end
end

local function jit_status_on()
  if not jitmod or type(jitmod.status) ~= "function" then return -1 end
  local ok, on = pcall(jitmod.status)
  if ok and type(on) == "boolean" then return on and 1 or 0 end
  return -1
end

local function engine_string(key)
  if jitmod and type(jitmod[key]) == "string" then
    return sanitize(jitmod[key])
  end
  return "unknown"
end

local function links_summary(js)
  if not js or type(js.links) ~= "table" then return "-1", "-1" end
  local loop = tonumber(js.links.loop) or 0
  local total = 0
  for _, v in pairs(js.links) do
    if type(v) == "number" then total = total + v end
  end
  return i_or_na(loop), i_or_na(total)
end

-- Emit the fixed 40-column driver row (columns 6..45 of the final TSV).
local function emit_row(o)
  local xs = o.xi_s
  local xjs = o.xi_jit_s
  local js = o.jit_s
  local vms = o.vm_s
  local loop_links, total_links = links_summary(js)
  local n = o.n or -1
  local checksum = o.checksum or "-1"
  local expected = o.expected or "-1"
  local verify = o.verify or "skip"
  local status = o.status or "FAIL"
  local reason = sanitize(o.reason or "none")
  local fields = {
    status,
    reason,
    i_or_na(n),
    checksum,
    expected,
    verify,
    xs and i_or_na(xs.compiled) or "-1",
    xs and i_or_na(xs.rejected) or "-1",
    xs and i_or_na(xs.fallbacks) or "-1",
    xs and i_or_na(xs.midfallbacks) or "-1",
    xs and i_or_na(xs.deopts) or "-1",
    xs and i_or_na(xs.executed) or "-1",
    xs and i_or_na(xs.xi_insns) or "-1",
    xs and i_or_na(xs.reused) or "-1",
    xjs and i_or_na(xjs.compile_attempts) or "-1",
    xjs and i_or_na(xjs.compile_rejections) or "-1",
    xjs and i_or_na(xjs.trace_built) or "-1",
    xjs and i_or_na(xjs.trace_aborts) or "-1",
    i_or_na(jit_status_on()),
    js and i_or_na(js.started) or "-1",
    js and i_or_na(js.compiled) or "-1",
    js and i_or_na(js.aborted) or "-1",
    js and i_or_na(js.mcode_retry) or "-1",
    js and i_or_na(js.blacklisted) or "-1",
    js and i_or_na(js.penalties) or "-1",
    loop_links,
    total_links,
    sec_or_na(o.compile_wall),
    sec_or_na(o.exec_wall),
    sec_or_na(o.exec_cpu),
    clock_source,
    vms and i_or_na(vms.mcode_bytes) or "-1",
    vms and i_or_na(vms.trace_count) or "-1",
    vms and i_or_na(vms.ir_instructions) or "-1",
    o.mem_kb and string.format("%.1f", o.mem_kb) or "-1.0",
    xi_api and "yes" or "no",
    jit_stats_api and "yes" or "no",
    vmstats_api and "yes" or "no",
    engine_string("arch"),
    engine_string("version")
  }
  io.write(table.concat(fields, "\t"), "\n")
  io.flush()
end

local function run_main()
  local wl_path = arg[1]
  local mode = arg[2] or "base"
  local scale = arg[3] or "smoke"
  local n_override = tonumber(arg[4])
  if not wl_path then
    emit_row({ status = "FAIL", reason = "missing_workload_argument" })
    return 1
  end
  if mode ~= "base" and mode ~= "xi_interp" and mode ~= "xi_jit" then
    emit_row({ status = "FAIL", reason = "bad_mode_" .. mode })
    return 1
  end

  local chunk, loaderr = loadfile(wl_path)
  if not chunk then
    emit_row({ status = "FAIL", reason = "loadfile_" .. sanitize(loaderr) })
    return 1
  end
  local okload, M = pcall(chunk)
  if not okload or type(M) ~= "table" or type(M.fn) ~= "function" then
    emit_row({ status = "FAIL",
               reason = "workload_load_" .. sanitize(okload and "bad_module" or M) })
    return 1
  end
  if type(M.make_args) ~= "function" or type(M.expected) ~= "function" then
    emit_row({ status = "FAIL", reason = "workload_missing_make_args_or_expected" })
    return 1
  end

  local n = n_override
  if not n then
    if scale == "timing" then n = M.bench_n else n = M.smoke_n end
  end
  if type(n) ~= "number" or n < 1 then
    emit_row({ status = "FAIL", reason = "bad_scale_or_n" })
    return 1
  end

  -- Keep setup/oracle loops out of workload trace statistics.
  if jitmod and type(jitmod.off) == "function" then
    pcall(jitmod.off, M.make_args)
    pcall(jitmod.off, M.expected)
  end

  local expected_val = M.expected(n)
  local args = M.make_args(n)
  local expected_str = fmt_val(expected_val)
  local mem_kb = collectgarbage("count")

  if mode == "base" then
    reset_stats()
    local w0 = now()
    local c0 = os.clock()
    local ok, got = pcall(M.fn, unpack_fn(args))
    local exec_wall = now() - w0
    local exec_cpu = os.clock() - c0
    local xi_s = get_xi_stats()
    local xi_jit_s = get_xi_jit_stats()
    local jit_s = get_jit_stats()
    local vm_s = get_vm_jit()
    local status, reason, verify, checksum
    if not ok then
      status, reason, verify, checksum = "FAIL", "runtime_" .. sanitize(got), "fail", "-1"
    elseif got == expected_val then
      status, reason, verify, checksum = "OK", "none", "ok", fmt_val(got)
    else
      status, reason, verify, checksum = "FAIL", "verify_mismatch", "fail", fmt_val(got)
    end
    emit_row({
      status = status, reason = reason, n = n,
      checksum = checksum, expected = expected_str, verify = verify,
      xi_s = xi_s, xi_jit_s = xi_jit_s, jit_s = jit_s, vm_s = vm_s,
      compile_wall = -1, exec_wall = exec_wall, exec_cpu = exec_cpu,
      mem_kb = collectgarbage("count")
    })
    return status == "OK" and 0 or 1
  end

  if mode == "xi_interp" then
    if not xi_api then
      emit_row({
        status = "SKIP", reason = "jit_xi_unavailable", n = n,
        expected = expected_str, verify = "skip",
        jit_s = get_jit_stats(), vm_s = get_vm_jit(),
        compile_wall = -1, exec_wall = -1, exec_cpu = -1,
        mem_kb = mem_kb
      })
      return 0
    end
    reset_stats()
    local t0 = now()
    local pok, w, cerr = pcall(xi.compile, M.fn)
    local compile_wall = now() - t0
    if not pok then
      emit_row({
        status = "FAIL", reason = "xi_compile_exception_" .. sanitize(w), n = n,
        expected = expected_str, verify = "skip",
        xi_s = get_xi_stats(), xi_jit_s = get_xi_jit_stats(),
        jit_s = get_jit_stats(), vm_s = get_vm_jit(),
        compile_wall = compile_wall, exec_wall = -1, exec_cpu = -1,
        mem_kb = collectgarbage("count")
      })
      return 1
    end
    if w == nil then
      emit_row({
        status = "SKIP", reason = "xi_rejected_" .. sanitize(cerr), n = n,
        expected = expected_str, verify = "skip",
        xi_s = get_xi_stats(), xi_jit_s = get_xi_jit_stats(),
        jit_s = get_jit_stats(), vm_s = get_vm_jit(),
        compile_wall = compile_wall, exec_wall = -1, exec_cpu = -1,
        mem_kb = collectgarbage("count")
      })
      return 0
    end
    local w0 = now()
    local c0 = os.clock()
    local ok, got = pcall(w, unpack_fn(args))
    local exec_wall = now() - w0
    local exec_cpu = os.clock() - c0
    local status, reason, verify, checksum
    if not ok then
      status, reason, verify, checksum = "FAIL", "runtime_" .. sanitize(got), "fail", "-1"
    elseif got == expected_val then
      status, reason, verify, checksum = "OK", "none", "ok", fmt_val(got)
    else
      status, reason, verify, checksum = "FAIL", "verify_mismatch", "fail", fmt_val(got)
    end
    emit_row({
      status = status, reason = reason, n = n,
      checksum = checksum, expected = expected_str, verify = verify,
      xi_s = get_xi_stats(), xi_jit_s = get_xi_jit_stats(),
      jit_s = get_jit_stats(), vm_s = get_vm_jit(),
      compile_wall = compile_wall, exec_wall = exec_wall, exec_cpu = exec_cpu,
      mem_kb = collectgarbage("count")
    })
    return status == "OK" and 0 or 1
  end

  -- mode == "xi_jit"
  if not xi_jit_api then
    emit_row({
      status = "SKIP",
      reason = xi_api and "jit_xi_jit_unavailable" or "jit_xi_unavailable",
      n = n, expected = expected_str, verify = "skip",
      xi_s = get_xi_stats(), jit_s = get_jit_stats(), vm_s = get_vm_jit(),
      compile_wall = -1, exec_wall = -1, exec_cpu = -1,
      mem_kb = mem_kb
    })
    return 0
  end
  reset_stats()
  local t0 = now()
  local pok, w, cerr = pcall(xi.jit.compile, M.fn)
  local compile_wall = now() - t0
  if not pok then
    emit_row({
      status = "FAIL", reason = "xi_jit_compile_exception_" .. sanitize(w), n = n,
      expected = expected_str, verify = "skip",
      xi_s = get_xi_stats(), xi_jit_s = get_xi_jit_stats(),
      jit_s = get_jit_stats(), vm_s = get_vm_jit(),
      compile_wall = compile_wall, exec_wall = -1, exec_cpu = -1,
      mem_kb = collectgarbage("count")
    })
    return 1
  end
  if w == nil then
    emit_row({
      status = "SKIP", reason = "xi_jit_rejected_" .. sanitize(cerr), n = n,
      expected = expected_str, verify = "skip",
      xi_s = get_xi_stats(), xi_jit_s = get_xi_jit_stats(),
      jit_s = get_jit_stats(), vm_s = get_vm_jit(),
      compile_wall = compile_wall, exec_wall = -1, exec_cpu = -1,
      mem_kb = collectgarbage("count")
    })
    return 0
  end
  local w0 = now()
  local c0 = os.clock()
  local ok, got = pcall(w, unpack_fn(args))
  local exec_wall = now() - w0
  local exec_cpu = os.clock() - c0
  local status, reason, verify, checksum
  if not ok then
    status, reason, verify, checksum = "FAIL", "runtime_" .. sanitize(got), "fail", "-1"
  elseif got == expected_val then
    status, reason, verify, checksum = "OK", "none", "ok", fmt_val(got)
  else
    status, reason, verify, checksum = "FAIL", "verify_mismatch", "fail", fmt_val(got)
  end
  emit_row({
    status = status, reason = reason, n = n,
    checksum = checksum, expected = expected_str, verify = verify,
    xi_s = get_xi_stats(), xi_jit_s = get_xi_jit_stats(),
    jit_s = get_jit_stats(), vm_s = get_vm_jit(),
    compile_wall = compile_wall, exec_wall = exec_wall, exec_cpu = exec_cpu,
    mem_kb = collectgarbage("count")
  })
  return status == "OK" and 0 or 1
end

local ok, rc = pcall(run_main)
if not ok then
  emit_row({ status = "FAIL", reason = "driver_exception_" .. sanitize(rc) })
  os.exit(1)
end
os.exit(rc or 0)
