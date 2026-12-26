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
--   luajit v3/selfhost/bootstrap.lua --fixedpoint-selftest --quiet
--
-- Stages:
--   stage 0: host compiler compiles guest source to SSA IR; host Lua runs
--            vm.lua interpreter over that IR.
--   stage 1: host compiler (native Lua) compiles compiler.lua to SSA IR C0;
--            our VM executes C0 to build compiler module C1 (compiler.lua
--            itself running on the self-hosted VM/IR); C1 compiles
--            opcodes.lua -> guest module OM1 (O1 map + names checked against
--            host O0/names); C1 compiles guest files, VM executes their IR.
--   stage 2: C1 compiles compiler.lua -> C1p and VM executes it to build C2;
--            C2 compiles opcodes.lua -> OM2/O2 (checked O+names), compiler.lua
--            -> C2p, and all modules opcodes/ir/lib/vm/compiler are compiled
--            with C0 (host), C1 and C2, verified with host ir0 against both
--            host and guest O maps, dumped and compared for deterministic
--            all-module fixed point. C2 compiles/runs guest files.
--   stage 3: same C0/C1/C2 and all-module fixed-point checks as stage 2, then
--            C2 (not the host compiler) compiles lib.lua and vm.lua to IR;
--            VM0 executes them to construct VM2 using guest-compiled OM2/O2;
--            C2-compiled guest IR runs on VM2 (VM-in-VM); also runs a guest
--            C2/VM0 smoke of ir_codec.lua (roundtrip of a C2-compiled proto,
--            with ir0 bound for verification on the host bootstrap floor).
--   --selfcheck: defaults to stage 2 if --stage is omitted, requires stage 2
--            or 3, validates guest opcode map O+names, checks C0==C1p==C2p
--            in addition to stage-2 C1p==C2p, and exits non-zero on any
--            fixed-point mismatch (compiler or all modules).
--   --fixedpoint-selftest: fast negative self-test that deliberately mutates
--            a module source and an instruction line in one generation and
--            verifies the fixed-point dump comparison rejects both.
--
-- Remaining host bootstrap floor: host LuaJIT executable, loadfile/io/os/arg
-- to read module source/tests and drive stages, and the minimal primitives
-- captured by lib.lua (see README.md). The VM interpreter code itself runs as
-- host Lua in VM0; VM2 is constructed from C2-compiled lib.lua+vm.lua IR and
-- executes C2-compiled guest IR. There is no standalone ELF/FI loader yet.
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
    "                     [--run FILE]... [--quiet] [--selfcheck]\n" ..
    "                     [--fixedpoint-selftest] [FILE...]\n")
  os.exit(2)
end

local function main()
  local base = script_base()
  local stage = 0
  local stage_explicit = false
  local files = {}
  local dump_file = nil
  local quiet = false
  local expect_fixed_point = false
  local fixedpoint_selftest = false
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
    elseif a == "--fixedpoint-selftest" then
      fixedpoint_selftest = true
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

  local function fmt_hash(h)
    return string.format("%08x", h)
  end

  local function verify_proto(proto, label, ops_list)
    local mods = ops_list or { opsmod0 }
    for mi = 1, #mods do
      local ok, err = ir0.verify(proto, mods[mi])
      if not ok then
        error(label .. ": IR verify failed: " .. tostring(err))
      end
    end
  end

  local function check_opmap(a, b, label)
    local same, detail = ir0.same_opmap(a, b)
    if not same then
      error(label .. ": opcode map O/names mismatch: " .. tostring(detail))
    end
  end

  local function compile_guest(C, src, name, O)
    local out = vm:call(C.compile, { n = 3, [1] = src, [2] = name, [3] = O })
    local proto = out[1]
    if type(proto) ~= "table" then
      error("guest compiler did not return a proto for " .. tostring(name))
    end
    return proto
  end

  local function check_module_fixedpoint(modname, d0, d1, d2)
    local h0, h1, h2 = ir0.hash(d0), ir0.hash(d1), ir0.hash(d2)
    if d0 ~= d1 or d1 ~= d2 then
      local detail
      if d0 ~= d1 then detail = "C0~=C1" else detail = "C1~=C2" end
      error("all-module fixed point mismatch for " .. tostring(modname) ..
        " (" .. detail .. ", bytes " .. tostring(#d0) .. "/" ..
        tostring(#d1) .. "/" .. tostring(#d2) .. ", hashes " ..
        fmt_hash(h0) .. "/" .. fmt_hash(h1) .. "/" .. fmt_hash(h2) .. ")")
    end
    return #d1, h1
  end

  local function build_c1()
    local compiler_src = read_file(base .. "/compiler.lua")
    local op_src = read_file(base .. "/opcodes.lua")
    local cp0 = compiler0.compile(compiler_src, "v3/selfhost/compiler.lua", O0)
    verify_proto(cp0, "host-compiled compiler IR", { opsmod0 })
    local C1 = vm:call_proto(cp0, { n = 0 })[1]
    if type(C1) ~= "table" or type(C1.compile) ~= "function" then
      error("stage1: compiler.lua did not return a compile function")
    end
    if not quiet then diag("[selfhost] stage1: C1 built on VM (host->VM load)") end

    local op0 = compiler0.compile(op_src, "v3/selfhost/opcodes.lua", O0)
    verify_proto(op0, "host-compiled opcodes.lua IR", { opsmod0 })
    local op1 = compile_guest(C1, op_src, "v3/selfhost/opcodes.lua", O0)
    verify_proto(op1, "C1-compiled opcodes.lua IR", { opsmod0 })
    local OM1 = vm:call_proto(op1, { n = 0 })[1]
    if type(OM1) ~= "table" or type(OM1.O) ~= "table" or
       type(OM1.names) ~= "table" then
      error("stage1: opcodes.lua did not return module with O/names tables")
    end
    check_opmap(opsmod0, OM1, "stage1: guest O1/names")
    if not quiet then diag("[selfhost] stage1: opcode map O1==O0 ok (names matched)") end
    return {
      compiler_src = compiler_src,
      op_src = op_src,
      cp0 = cp0,
      C1 = C1,
      OM1 = OM1,
      O1 = OM1.O,
      op0 = op0,
      op1 = op1,
    }
  end

  local function build_c2(ctx)
    local t1 = os.clock()
    local cp1 = compile_guest(ctx.C1, ctx.compiler_src,
      "v3/selfhost/compiler.lua", ctx.O1)
    verify_proto(cp1, "stage2 C1-compiled compiler IR", { opsmod0, ctx.OM1 })
    local C2 = vm:call_proto(cp1, { n = 0 })[1]
    if type(C2) ~= "table" or type(C2.compile) ~= "function" then
      error("stage2: C1-compiled compiler did not return compile")
    end

    local op2 = compile_guest(C2, ctx.op_src, "v3/selfhost/opcodes.lua", ctx.O1)
    verify_proto(op2, "C2-compiled opcodes.lua IR", { opsmod0, ctx.OM1 })
    local OM2 = vm:call_proto(op2, { n = 0 })[1]
    if type(OM2) ~= "table" or type(OM2.O) ~= "table" or
       type(OM2.names) ~= "table" then
      error("stage2: C2-compiled opcodes.lua did not return O/names tables")
    end
    check_opmap(ctx.OM1, OM2, "stage2: guest O2/names")
    check_opmap(opsmod0, OM2, "stage2: guest O2/names vs host")
    ctx.OM2, ctx.O2, ctx.C2, ctx.op2 = OM2, OM2.O, C2, op2
    ctx.cp1 = cp1

    local cp2 = compile_guest(C2, ctx.compiler_src,
      "v3/selfhost/compiler.lua", ctx.O2)
    verify_proto(cp2, "stage2 C2-compiled compiler IR",
      { opsmod0, ctx.OM1, ctx.OM2 })
    ctx.cp2 = cp2

    local d0 = ir0.dump(ctx.cp0, opsmod0)
    local d1 = ir0.dump(cp1, opsmod0)
    local d2 = ir0.dump(cp2, opsmod0)
    if d1 ~= d2 then
      error("stage2: compiler IR fixed point mismatch (len " .. #d1 ..
        " vs " .. #d2 .. ")")
    end
    if expect_fixed_point then
      if d0 ~= d1 then
        error("selfcheck: C0==C1p fixed point mismatch (len " .. #d0 ..
          " vs " .. #d1 .. ")")
      end
      if not quiet then
        diag("[selfhost] selfcheck: C0==C1p==C2p fixed point ok " ..
             "(O1==O0, O2==O1, dump bytes=%d, hash=%s, %.3fs)",
             #d1, fmt_hash(ir0.hash(d1)), os.clock() - t1)
      end
    end
    if not quiet then
      diag("[selfhost] stage2: C1p==C2p fixed point ok " ..
           "(dump bytes=%d, hash=%s, %.3fs)",
           #d1, fmt_hash(ir0.hash(d1)), os.clock() - t1)
    end
    return C2, cp2
  end

  local function build_all_modules(ctx)
    local mods = { "opcodes.lua", "ir.lua", "lib.lua", "vm.lua", "compiler.lua" }
    local res = { protos0 = {}, protos1 = {}, protos2 = {} }
    local total_bytes = 0
    local t0 = os.clock()
    for mi = 1, #mods do
      local modname = mods[mi]
      local p0, p1, p2
      if modname == "opcodes.lua" then
        p0, p1, p2 = ctx.op0, ctx.op1, ctx.op2
        verify_proto(p1, "all-module C1-compiled " .. modname .. " IR",
          { opsmod0, ctx.OM1 })
        verify_proto(p2, "all-module C2-compiled " .. modname .. " IR",
          { opsmod0, ctx.OM1, ctx.OM2 })
      elseif modname == "compiler.lua" then
        p0, p1, p2 = ctx.cp0, ctx.cp1, ctx.cp2
        verify_proto(p0, "all-module C0-compiled " .. modname .. " IR",
          { opsmod0 })
        verify_proto(p1, "all-module C1-compiled " .. modname .. " IR",
          { opsmod0, ctx.OM1 })
        verify_proto(p2, "all-module C2-compiled " .. modname .. " IR",
          { opsmod0, ctx.OM1, ctx.OM2 })
      else
        local src = read_file(base .. "/" .. modname)
        local cname = "v3/selfhost/" .. modname
        p0 = compiler0.compile(src, cname, O0)
        verify_proto(p0, "all-module C0-compiled " .. modname .. " IR",
          { opsmod0 })
        p1 = compile_guest(ctx.C1, src, cname, ctx.O1)
        verify_proto(p1, "all-module C1-compiled " .. modname .. " IR",
          { opsmod0, ctx.OM1 })
        p2 = compile_guest(ctx.C2, src, cname, ctx.O2)
        verify_proto(p2, "all-module C2-compiled " .. modname .. " IR",
          { opsmod0, ctx.OM1, ctx.OM2 })
      end
      local d0 = ir0.dump(p0, opsmod0)
      local d1 = ir0.dump(p1, opsmod0)
      local d2 = ir0.dump(p2, opsmod0)
      local bytes, h = check_module_fixedpoint(modname, d0, d1, d2)
      total_bytes = total_bytes + bytes
      res.protos0[modname], res.protos1[modname], res.protos2[modname] =
        p0, p1, p2
      if not quiet then
        diag("[selfhost] fixedpoint %s ok " ..
             "(C0==C1==C2 bytes=%d hash=%s)", modname, bytes, fmt_hash(h))
      end
    end
    check_opmap(opsmod0, ctx.OM1, "all-module opcodes O0/O1")
    check_opmap(ctx.OM1, ctx.OM2, "all-module opcodes O1/O2")
    res.total_bytes = total_bytes
    diag("[selfhost] all-module fixed point ok " ..
         "(5 modules: opcodes.lua, ir.lua, lib.lua, vm.lua, compiler.lua; " ..
         "dump bytes=%d, %.3fs)", total_bytes, os.clock() - t0)
    return res
  end

  local function run_fixedpoint_selftest()
    local ctx = build_c1()
    local src = ctx.op_src
    local mutated = string.gsub(src, '"ADD"', '"AXD"', 1)
    if mutated == src then
      error("fixedpoint selftest: module mutation setup failed")
    end
    local p0 = compiler0.compile(src, "v3/selfhost/opcodes.lua", O0)
    verify_proto(p0, "selftest module base", { opsmod0 })
    local p1 = compile_guest(ctx.C1, mutated, "v3/selfhost/opcodes.lua", ctx.O1)
    verify_proto(p1, "selftest module mutated", { opsmod0, ctx.OM1 })
    local d0 = ir0.dump(p0, opsmod0)
    local d1 = ir0.dump(p1, opsmod0)
    local ok, err = pcall(check_module_fixedpoint,
      "selftest-module", d0, d1, d1)
    if ok then
      error("fixedpoint selftest: module mutation was NOT detected")
    end
    if string.find(tostring(err), "fixed point mismatch", 1, true) == nil then
      error("fixedpoint selftest: unexpected module error: " .. tostring(err))
    end
    diag("[selfhost] fixedpoint negative module mutation detected ok")

    local lp0 = compiler0.compile(src, "v3/selfhost/opcodes.lua", O0)
    local lp1 = compile_guest(ctx.C1, src, "v3/selfhost/opcodes.lua", ctx.O1)
    verify_proto(lp0, "selftest line base", { opsmod0 })
    verify_proto(lp1, "selftest line", { opsmod0, ctx.OM1 })
    local ld0 = ir0.dump(lp0, opsmod0)
    local ld1_before = ir0.dump(lp1, opsmod0)
    if ld0 ~= ld1_before then
      error("fixedpoint selftest: line baseline mismatch before mutation")
    end
    local mutated_line = false
    for bi = 1, #lp1.blocks do
      local b = lp1.blocks[bi]
      if #b.instrs > 0 then
        local ins = b.instrs[1]
        ins.line = (ins.line or 0) + 1
        mutated_line = true
        break
      end
    end
    if not mutated_line then
      error("fixedpoint selftest: no instruction available for line mutation")
    end
    verify_proto(lp1, "selftest line mutated", { opsmod0, ctx.OM1 })
    local ld1 = ir0.dump(lp1, opsmod0)
    local ok2, err2 = pcall(check_module_fixedpoint,
      "selftest-line", ld0, ld1, ld1)
    if ok2 then
      error("fixedpoint selftest: line mutation was NOT detected")
    end
    if string.find(tostring(err2), "fixed point mismatch", 1, true) == nil then
      error("fixedpoint selftest: unexpected line error: " .. tostring(err2))
    end
    diag("[selfhost] fixedpoint negative line mutation detected ok")
    diag("[selfhost] fixedpoint negative selftest ok (module+line mutation rejected)")
  end

  if fixedpoint_selftest then
    run_fixedpoint_selftest()
    return
  end

  local compiler_fn = nil     -- callable compile(source, chunkname, ops)
  local compiler_kind = nil
  local run_proto_fn = function(proto)
    vm:call_proto(proto, { n = 0 })
  end

  if stage == 0 then
    compiler_fn = function(src, name, O)
      return compiler0.compile(src, name, O or O0)
    end
    compiler_kind = "host"
    local dump_proto = nil
    if dump_file ~= nil then
      local src = read_file(dump_file)
      dump_proto = compiler_fn(src, dump_file)
      verify_proto(dump_proto, "dump " .. tostring(dump_file), { opsmod0 })
    end
    local prepared = {}
    for fi = 1, #files do
      local f = files[fi]
      local src = read_file(f)
      local proto = compiler_fn(src, f)
      verify_proto(proto, "IR verify failed for " .. tostring(f), { opsmod0 })
      prepared[fi] = proto
    end
    if dump_proto ~= nil then print(ir0.dump(dump_proto, opsmod0)) end
    for fi = 1, #prepared do run_proto_fn(prepared[fi]) end
  elseif stage == 1 then
    local ctx = build_c1()
    local C1, O1, OM1 = ctx.C1, ctx.O1, ctx.OM1
    compiler_fn = function(src, name, O)
      return compile_guest(C1, src, name, O or O1)
    end
    compiler_kind = "C1"
    local dump_proto = nil
    if dump_file ~= nil then
      local src = read_file(dump_file)
      dump_proto = compiler_fn(src, dump_file)
      verify_proto(dump_proto, "dump " .. tostring(dump_file),
        { opsmod0, OM1 })
    end
    local prepared = {}
    for fi = 1, #files do
      local f = files[fi]
      local src = read_file(f)
      local proto = compiler_fn(src, f)
      verify_proto(proto, "IR verify failed for " .. tostring(f),
        { opsmod0, OM1 })
      prepared[fi] = proto
    end
    if dump_proto ~= nil then print(ir0.dump(dump_proto, opsmod0)) end
    for fi = 1, #prepared do run_proto_fn(prepared[fi]) end
  else
    -- stage 2 or 3: always build fixed C2 guest compiler generation.
    local ctx = build_c1()
    local C2 = build_c2(ctx)
    local O2, OM2 = ctx.O2, ctx.OM2
    compiler_fn = function(src, name, O)
      return compile_guest(C2, src, name, O or O2)
    end
    if stage == 2 then
      compiler_kind = "C2"
    else
      compiler_kind = "C2+nestedVM"
    end

    -- Compile guest/dump inputs with C2 first so invalid inputs fail before
    -- the extra all-module fixed-point work and stage3 VM2 construction.
    local dump_proto = nil
    if dump_file ~= nil then
      local src = read_file(dump_file)
      dump_proto = compiler_fn(src, dump_file)
      verify_proto(dump_proto, "dump " .. tostring(dump_file),
        { opsmod0, ctx.OM1, OM2 })
    end
    local prepared = {}
    for fi = 1, #files do
      local f = files[fi]
      local src = read_file(f)
      local proto = compiler_fn(src, f)
      verify_proto(proto, "IR verify failed for " .. tostring(f),
        { opsmod0, ctx.OM1, OM2 })
      prepared[fi] = proto
    end

    local allmods = build_all_modules(ctx)

    if stage == 3 then
      -- Nested VM-in-VM: C2 compiles lib.lua and vm.lua to IR (already
      -- verified/dumped in all-module fixed point); VM0 executes them to
      -- build VM2 using guest-compiled OM2/O2, then C2-compiled guest IR
      -- executes on VM2.
      local libp = allmods.protos2["lib.lua"]
      local vmp = allmods.protos2["vm.lua"]
      local t0 = os.clock()
      local libm = vm:call_proto(libp, { n = 0 })[1]
      local vmm = vm:call_proto(vmp, { n = 0 })[1]
      if type(vmm) ~= "table" or type(vmm.new) ~= "function" then
        error("stage3: vm.lua did not return module with new()")
      end
      local rnew = vm:call(vmm.new, { n = 2, [1] = libm, [2] = OM2 })
      local vm2 = rnew[1]
      if type(vm2) ~= "table" then error("stage3: nested VM construction failed") end
      local call_proto2 = vm:gettable(vm2, "call_proto")
      if type(call_proto2) ~= "function" then
        error("stage3: nested VM missing call_proto")
      end
      if not quiet then
        diag("[selfhost] stage3: nested VM2 built from C2-compiled lib.lua+vm.lua IR on VM " ..
             "(O2/names, %.3fs)", os.clock() - t0)
      end
      run_proto_fn = function(proto)
        vm:call(call_proto2, { n = 2, [1] = vm2, [2] = proto })
      end

      -- Guest C2/VM0 codec smoke: compile ir_codec.lua with C2 and run it
      -- on VM0 (bound to host ir0 for verify), round-tripping a C2 proto.
      local tcodec = os.clock()
      local codec_src = read_file(base .. "/ir_codec.lua")
      local codec_proto = compile_guest(C2, codec_src,
        "v3/selfhost/ir_codec.lua", O2)
      verify_proto(codec_proto, "stage3 C2-compiled ir_codec.lua IR",
        { opsmod0, ctx.OM1, OM2 })
      local cg = vm:call_proto(codec_proto, { n = 0 })[1]
      if type(cg) ~= "table" or type(cg.serialize) ~= "function" or
         type(cg.deserialize) ~= "function" then
        error("stage3: guest ir_codec.lua missing serialize/deserialize")
      end
      vm:call(cg.bind_ir, { n = 1, [1] = ir0 })
      local smoke_proto = prepared[1]
      if smoke_proto == nil then
        smoke_proto = compiler_fn("local x = 1\nreturn x + 2\n", "codec_smoke.lua")
      end
      local ser = vm:call(cg.serialize,
        { n = 2, [1] = smoke_proto, [2] = opsmod0 })
      local cbytes = ser[1]
      if type(cbytes) ~= "string" then
        error("stage3: guest codec serialize failed: " .. tostring(ser[2]))
      end
      local des = vm:call(cg.deserialize,
        { n = 2, [1] = cbytes, [2] = opsmod0 })
      local cproto = des[1]
      if type(cproto) ~= "table" then
        error("stage3: guest codec deserialize failed: " .. tostring(des[2]))
      end
      if ir0.dump(smoke_proto, opsmod0) ~= ir0.dump(cproto, opsmod0) then
        error("stage3: guest codec roundtrip dump mismatch")
      end
      local rese = vm:call(cg.serialize,
        { n = 2, [1] = cproto, [2] = opsmod0 })
      if rese[1] ~= cbytes then
        error("stage3: guest codec repeat serialize mismatch")
      end
      if not quiet then
        diag("[selfhost] stage3: guest C2/VM0 ir_codec smoke ok " ..
             "(roundtrip bytes=%d, %.3fs)", #cbytes, os.clock() - tcodec)
      end
    end

    if dump_proto ~= nil then print(ir0.dump(dump_proto, opsmod0)) end
    for fi = 1, #prepared do run_proto_fn(prepared[fi]) end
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
