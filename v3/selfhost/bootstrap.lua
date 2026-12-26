-- v3/selfhost/bootstrap.lua
-- Host-side bootstrap driver for the self-hosted SSA compiler/VM prototype.
--
-- Run with the official host luajit (default or -joff):
--   luajit v3/selfhost/bootstrap.lua --stage 0 --run tests/01_arith_logic.lua
--   luajit v3/selfhost/bootstrap.lua --stage 1 --run tests/02_fib_recursion.lua
--   luajit v3/selfhost/bootstrap.lua --stage 2 --run tests/03_loops_phi.lua
--   luajit v3/selfhost/bootstrap.lua --stage 3 --run tests/03_loops_phi.lua
--   luajit v3/selfhost/bootstrap.lua --stage 1 tests/*.lua
--   luajit v3/selfhost/bootstrap.lua --dump tests/03_loops_phi.lua
--   luajit v3/selfhost/bootstrap.lua --selfcheck
--
-- Stages:
--   stage 0: host compiler compiles guest source to SSA IR; host Lua runs
--            vm.lua interpreter over that IR.
--   stage 1: host compiler (native Lua) compiles compiler.lua to SSA IR C0;
--            our VM executes C0 to build compiler module C1 (compiler.lua
--            itself running on the self-hosted VM/IR); C1 compiles guest
--            files, VM executes their IR. opcodes.lua is also executed on
--            the VM to provide the opcode table to C1.
--   stage 2: C1 compiles compiler.lua again -> C1p; VM executes C1p to build
--            C2; C2 compiles compiler.lua -> C2p; dump(C1p) == dump(C2p)
--            fixed point is checked, and C2 compiles/runs guest files.
--   stage 3 (--nested): host compiler compiles lib.lua and vm.lua to IR; the
--            VM executes them to construct VM2, and test IR runs on VM2
--            (the VM interpreter itself runs as guest IR on VM0; VM0 still
--            runs as host Lua). Useful as a VM-in-VM smoke/selfhost step.
--   --selfcheck: defaults to stage 2 if --stage is omitted, validates the
--            guest opcode map O1 == O0, checks C0==C1p in addition to the
--            stage-2 C1p==C2p fixed point, and exits non-zero on any mismatch.
--            With explicit --stage 3 it also runs the fixed-point selfcheck
--            before the nested VM smoke step.
--
-- Remaining host bootstrap floor: host LuaJIT executable, loadfile/io to
-- read module source and tests, and the lib.lua captured primitives
-- (see README.md). The VM interpreter code itself runs as host Lua, not yet
-- as a standalone ELF; nested VM-in-VM is future work.
-- Diagnostics go to stderr; guest stdout is unchanged for differential runs.

local function script_base()
  local a0 = arg and arg[0] or "bootstrap.lua"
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

local function load_host_module(base, name)
  local path = base .. "/" .. name .. ".lua"
  local fn, err = loadfile(path)
  if not fn then error("cannot load " .. path .. ": " .. tostring(err)) end
  return fn()
end

local function diag(fmt, ...)
  io.stderr:write(string.format(fmt, ...) .. "\n")
end

local function usage(msg)
  if msg ~= nil then
    io.stderr:write("bootstrap: " .. msg .. "\n")
  end
  io.stderr:write(
    "usage: bootstrap.lua [--base DIR] [--stage 0..3] [--dump FILE]\n" ..
    "                     [--run FILE]... [--quiet] [--selfcheck] [FILE...]\n")
  os.exit(2)
end

local function same_opmap(a, b, names)
  if type(a) ~= "table" or type(b) ~= "table" then
    return false, "opcode maps are not tables"
  end
  for i = 1, #names do
    local nm = names[i]
    if a[nm] ~= b[nm] then
      return false, nm .. " host=" .. tostring(a[nm]) ..
        " guest=" .. tostring(b[nm])
    end
  end
  for k, v in pairs(a) do
    if b[k] ~= v then
      return false, tostring(k) .. " host=" .. tostring(v) ..
        " guest=" .. tostring(b[k])
    end
  end
  for k, v in pairs(b) do
    if a[k] ~= v then
      return false, tostring(k) .. " guest=" .. tostring(v) ..
        " host=" .. tostring(a[k])
    end
  end
  return true, nil
end

local function main()
  local base = script_base()
  local stage = 0
  local stage_explicit = false
  local files = {}
  local dump_file = nil
  local quiet = false
  local expect_fixed_point = false
  local argv = arg or {}
  local i = 1
  local end_opts = false
  while i <= #argv do
    local a = argv[i]
    if end_opts then
      files[#files + 1] = a
    elseif a == "--" then
      end_opts = true
    elseif a == "--base" then
      i = i + 1
      local v = argv[i]
      if v == nil or v == "" then usage("missing argument for --base") end
      base = v
    elseif a == "--stage" then
      i = i + 1
      local v = argv[i]
      if v == nil or v == "" then usage("missing argument for --stage") end
      local n = tonumber(v)
      if n == nil or n ~= math.floor(n) or n < 0 or n > 3 then
        usage("invalid --stage value: " .. tostring(v))
      end
      stage = n
      stage_explicit = true
    elseif a == "--dump" then
      i = i + 1
      local v = argv[i]
      if v == nil or v == "" then usage("missing argument for --dump") end
      dump_file = v
    elseif a == "--quiet" then
      quiet = true
    elseif a == "--selfcheck" then
      expect_fixed_point = true
    elseif a == "--run" then
      i = i + 1
      local v = argv[i]
      if v == nil or v == "" then usage("missing argument for --run") end
      files[#files + 1] = v
    elseif string.sub(a, 1, 1) == "-" and a ~= "-" then
      usage("unknown option: " .. a)
    else
      files[#files + 1] = a
    end
    i = i + 1
  end

  if expect_fixed_point and not stage_explicit then
    stage = 2
  elseif expect_fixed_point and stage < 2 then
    usage("--selfcheck requires --stage 2 or 3 (or omit --stage)")
  end

  local t_start = os.clock()
  local opsmod0 = load_host_module(base, "opcodes")
  local compiler0 = load_host_module(base, "compiler")
  local ir0 = load_host_module(base, "ir")
  local vmmod = load_host_module(base, "vm")
  local libmod = load_host_module(base, "lib")
  local O0 = opsmod0.O

  local vm = vmmod.new(libmod, opsmod0)

  local compiler_fn = nil     -- callable compile(source, chunkname, ops)
  local compiler_kind = nil
  local ops_for_verify = nil  -- nil means host O0 map only
  local run_proto_fn = function(proto)
    vm:call_proto(proto, { n = 0 })
  end

  local function verify_proto(proto, label, guest_ops)
    local ok, err = ir0.verify(proto, opsmod0)
    if not ok then
      error(label .. ": IR verify failed: " .. tostring(err))
    end
    if guest_ops ~= nil then
      local ok2, err2 = ir0.verify(proto, guest_ops)
      if not ok2 then
        error(label .. ": IR verify failed with guest opmap: " .. tostring(err2))
      end
    end
  end

  local function build_c1()
    -- Build C1: host compiler compiles compiler.lua; VM runs it.
    local compiler_src = read_file(base .. "/compiler.lua")
    local cp0 = compiler0.compile(compiler_src, "v3/selfhost/compiler.lua", O0)
    verify_proto(cp0, "host-compiled compiler IR", nil)
    local r1 = vm:call_proto(cp0, { n = 0 })
    local C1 = r1[1]
    if type(C1) ~= "table" or type(C1.compile) ~= "function" then
      error("stage1: compiler.lua did not return a compile function")
    end
    if not quiet then diag("[selfhost] stage1: C1 built on VM (host->VM load)")
    end
    -- Load opcodes.lua on the VM via C1 to get a guest opcode map.
    local op_src = read_file(base .. "/opcodes.lua")
    local op_proto = vm:call(C1.compile,
      { n = 3, [1] = op_src, [2] = "v3/selfhost/opcodes.lua", [3] = O0 })
    local opout = op_proto[1]
    verify_proto(opout, "guest-compiled opcodes.lua IR", nil)
    local opres = vm:call_proto(opout, { n = 0 })
    local OM1 = opres[1]
    if type(OM1) ~= "table" or type(OM1.O) ~= "table" then
      error("stage1: opcodes.lua did not return module with O table")
    end
    local O1 = OM1.O
    local same, detail = same_opmap(O0, O1, opsmod0.names or {})
    if not same then
      error("stage1: guest O1 opcode map mismatch with host O0: " ..
        tostring(detail))
    end
    if not quiet then diag("[selfhost] stage1: opcode map O1==O0 ok")
    end
    return {
      compiler_src = compiler_src,
      cp0 = cp0,
      C1 = C1,
      O1 = O1,
      OM1 = OM1,
    }
  end

  local function build_c2(ctx)
    local t1 = os.clock()
    local out1 = vm:call(ctx.C1.compile,
      { n = 3, [1] = ctx.compiler_src, [2] = "v3/selfhost/compiler.lua",
        [3] = ctx.O1 })
    local cp1 = out1[1]
    verify_proto(cp1, "stage2 C1-compiled compiler IR", ctx.OM1)
    local r2 = vm:call_proto(cp1, { n = 0 })
    local C2 = r2[1]
    if type(C2) ~= "table" or type(C2.compile) ~= "function" then
      error("stage2: C1-compiled compiler did not return compile")
    end
    local out2 = vm:call(C2.compile,
      { n = 3, [1] = ctx.compiler_src, [2] = "v3/selfhost/compiler.lua",
        [3] = ctx.O1 })
    local cp2 = out2[1]
    verify_proto(cp2, "stage2 C2-compiled compiler IR", ctx.OM1)
    local d1 = ir0.dump(cp1, opsmod0)
    local d2 = ir0.dump(cp2, opsmod0)
    if d1 ~= d2 then
      error("stage2: compiler IR fixed point mismatch (len " .. #d1 ..
        " vs " .. #d2 .. ")")
    end
    if expect_fixed_point then
      local d0 = ir0.dump(ctx.cp0, opsmod0)
      if d0 ~= d1 then
        error("selfcheck: C0==C1p fixed point mismatch (len " .. #d0 ..
          " vs " .. #d1 .. ")")
      end
      if not quiet then
        diag("[selfhost] selfcheck: C0==C1p==C2p fixed point ok " ..
             "(O1==O0, dump bytes=%d, %.3fs)", #d1, os.clock() - t1)
      end
    end
    if not quiet then
      diag("[selfhost] stage2: C1p==C2p fixed point ok (dump bytes=%d, %.3fs)",
           #d1, os.clock() - t1)
    end
    return C2, cp2
  end

  if stage == 0 then
    compiler_fn = function(src, name, O)
      return compiler0.compile(src, name, O or O0)
    end
    compiler_kind = "host"
  elseif stage >= 3 then
      if expect_fixed_point then
        local ctx3 = build_c1()
        build_c2(ctx3)
      end
      -- Nested VM-in-VM: compile lib.lua and vm.lua themselves to IR, run
      -- them on the outer VM0 to build VM2, then execute guest IR on VM2.
      local lib_src = read_file(base .. "/lib.lua")
      local vm_src = read_file(base .. "/vm.lua")
      local t0 = os.clock()
      local libp = compiler0.compile(lib_src, "v3/selfhost/lib.lua", O0)
      local vmp = compiler0.compile(vm_src, "v3/selfhost/vm.lua", O0)
      verify_proto(libp, "stage3 lib.lua IR", nil)
      verify_proto(vmp, "stage3 vm.lua IR", nil)
      local libm = vm:call_proto(libp, { n = 0 })[1]
      local vmm = vm:call_proto(vmp, { n = 0 })[1]
      if type(vmm) ~= "table" or type(vmm.new) ~= "function" then
        error("stage3: vm.lua did not return module with new()")
      end
      local rnew = vm:call(vmm.new, { n = 2, [1] = libm, [2] = opsmod0 })
      local vm2 = rnew[1]
      if type(vm2) ~= "table" then error("stage3: nested VM construction failed") end
      local call_proto2 = vm:gettable(vm2, "call_proto")
      if type(call_proto2) ~= "function" then
        error("stage3: nested VM missing call_proto")
      end
      if not quiet then
        diag("[selfhost] stage3: nested VM2 built from lib.lua+vm.lua IR on VM (%.3fs)",
             os.clock() - t0)
      end
      compiler_fn = function(src, name, O)
        return compiler0.compile(src, name, O or O0)
      end
      compiler_kind = "host+nestedVM"
      run_proto_fn = function(proto)
        vm:call(call_proto2, { n = 2, [1] = vm2, [2] = proto })
      end
  else
    local ctx = build_c1()
    local C1, O1, OM1 = ctx.C1, ctx.O1, ctx.OM1
    ops_for_verify = OM1
    if stage == 1 then
      compiler_fn = function(src, name, O)
        local out = vm:call(C1.compile,
          { n = 3, [1] = src, [2] = name, [3] = O or O1 })
        return out[1]
      end
      compiler_kind = "C1"
    else
      -- Stage 2: C1 compiles compiler.lua -> cp1; run cp1 to get C2.
      local C2 = build_c2(ctx)
      compiler_fn = function(src, name, O)
        local out = vm:call(C2.compile,
          { n = 3, [1] = src, [2] = name, [3] = O or O1 })
        return out[1]
      end
      compiler_kind = "C2"
    end
  end

  if dump_file ~= nil then
    local src = read_file(dump_file)
    local proto = compiler_fn(src, dump_file)
    verify_proto(proto, "dump " .. tostring(dump_file), ops_for_verify)
    print(ir0.dump(proto, opsmod0))
  end

  for fi = 1, #files do
    local f = files[fi]
    local src = read_file(f)
    local proto = compiler_fn(src, f)
    verify_proto(proto, "IR verify failed for " .. tostring(f), ops_for_verify)
    run_proto_fn(proto)
  end

  if not quiet then
    diag("[selfhost] stage=%d compiler=%s files=%d elapsed=%.3fs",
         stage, tostring(compiler_kind), #files, os.clock() - t_start)
  end
end

local ok, err = pcall(main)
if not ok then
  io.stderr:write("bootstrap error: " .. tostring(err) .. "\n")
  os.exit(1)
end
