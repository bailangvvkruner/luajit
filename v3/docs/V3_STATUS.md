# LuaJIT v3 想法落地状态与总报告（2026-12-26）

本文汇总基于官方 LuaJIT 2.1 HEAD（`b82d612`）落实 Mike Pall / #1092 LuaJIT 3.0
构想的全部本地实验分支与集成分支 `v3-integ`。所有工作均使用官方 C + DynASM + Lua
代码库与目录/风格；未使用 Rust（此前 Rust 尝试已归档、未继续）。未 push 到 GitHub，
未伪造官方 “LuaJIT 3.0” 版本号。

## 1. 分支与提交

| 分支 | 最终提交 | 内容 |
|---|---|---|
| `v3-base` | `b82d612` | 官方 LuaJIT 2.1 HEAD 基线（已含 #1475 大部分语法 backport） |
| `v3/selfhost` | `893e524` | 纯 Lua SSA 编译器/IR verifier/解释器/builtins/stage0–3 bootstrap 原型 |
| `v3/jit` | `f1dfd0f` | JIT fallback telemetry + 扩展录制覆盖减少 NYI 回退 |
| `v3/instr` | `b023890` | VM 自省 C/Lua API、assert dump、源码行断点 |
| `v3/ffi` | `36e5894` | 64 位位段 + partial 128 位整数 |
| `v3/gc` | `3525cdc` | 分配器限额/C API、辅助内存计量与 pacing、meminfo/memprofile、加固 |
| `v3/syntax` | `d2a028c` | `//`/`//=`/`__idiv`、位运算元方法、复合赋值第三参 `true`、命名 vararg `...name` |
| `v3/global` | `e97b2b7` | 可选 Global+ 加载期绑定、顶层 require 提升、linter |
| `v3/pattern` | `97ebdba` | 有界 memoized Lua pattern 引擎重写（防 ReDoS/缓存/低分配） |
| `v3-integ` | 集成分支 | 以上全部分支合并 + 最终文档/门禁/构建修正 |

集成工作树：`/workspace/luajit3/integ`；持久仓库：
`/workspace/luajit-arena/repos/LuaJIT_LuaJIT`。详细设计与各组件限制见
`v3/docs/` 下各专题文档（`V3_DESIGN.md`、`selfhost-ssa-report.md`、
`JIT_FALLBACK.md`、`VM_INTROSPECTION.md`、`FFI_V3.md`、`GC_API.md`、
`GLOBAL_PLUS.md`、`PATTERN_REWRITE.md`）。

## 2. 已完成能力

### 2.1 Syntax Extensions（#1475 未 backport 部分）
- `//` / `//=` / `__idiv`，含常量折叠、FFI/cdata 特殊值（除零、`INT64_MIN // -1`）。
- 位运算元方法 `__bnot/__band/__bor/__bxor/__shl/__shr/__sar`，保留数字/`bit.*` 快路径。
- 复合赋值统一为 `BC_COMPOUND`，所有运算符（含 `//=`、位运算、`..=`）调用元方法时第三参为 `true`。
- 命名 vararg `...name`：const 表（数组 1..n + 字段 `n`），支持 nil 计数、方法/短函数/尾调用。
- 新 opcode 追加在既有 opcode 之后以保持编号；`BCDUMP_F_EXT` 标记扩展 dump，使用扩展
  opcode 的原型暂标 `PROTO_NOJIT`（x64 解释器语义与 `-joff` 一致，暂未录制 trace）。
- 仅修改 `vm_x64.dasc`；普通源码 dump 与基线一致。

### 2.2 Pattern Matching Rewrite
- `src/lib_string.c` 重写：token 编译（延迟错误 token）、快速递归匹配 + 显式栈迭代回退、
  有界 failed-state memo（runlen/DSU 候选跳过）、backref 累计预算、mandatory literal
  预过滤、literal match 快路径、16-entry 直接映射 per-thread 缓存、静态 class bitmap、
  大/复杂 pattern 堆回退、有界 aux（8 MiB）。
- ReDoS 防护：无 backref 模式多项式有界；backref 超预算返回兼容 `pattern too complex`；
  TLS 不支持平台禁用缓存而非共享可变状态。
- 测试：`pattern_semantics.lua` 157 项、`pattern_redos.lua` 30 项（默认/`-joff` 均通过）；
  差分 168 行边界 + 2,500 随机用例/10,000 输出行与基线逐字节一致；ASan/UBSan 下无内存错误。
- 性能：22 项微基准相对基线几何平均 **0.875x JIT / 0.876x `-joff`**（约快 12.5%）；
  牺牲项：`balanced` 约 1.07–1.09x、`cache_churn` 约 1.05x/1.49x。

### 2.3 Garbage Collector
- `collectgarbage` 扩展：`setallocatorlimit` / `getallocatorlimit` / `allocated` /
  `meminfo` / `memprofile`；原 stop/restart/collect/count/step/setpause/setstepmul/isrunning 不变。
- C API（`src/lua.h`）：选项 10–14、`lua_gc_allocated/peak/setallocatorlimit/getallocatorlimit/meminfo` 等。
- 限额超限先紧急全量 GC，再抛可捕获 `not enough memory`；安全点延期、防递归 GC 死锁、
  recent 对象保护。JIT/FFI callback mcode 纳入 total/peak/GC pacing；profiler 9 类对象 +
  9 类 aux 严格一致；加固表/缓冲/字符串/trace 溢出、部分构造对象 GC 安全、`string.rep`
  异常重复次数拒绝。
- 测试：`run_gc_tests.lua` 5/5（JIT/`-joff`、普通及 `LUAJIT_USE_SYSMALLOC`）；
  C API smoke 通过；文档 `GC_API.md` + `doc/extensions.html`。

### 2.4 Global+ Scope（可选开关）
- CLI `--global-plus` / `--global-plus-strict`、env `LUAJIT_GLOBAL_PLUS`、C API
  `luaJIT_setglobalplus`；默认关闭。
- 加载期快照绑定全局/模块字段/`math.pi`/嵌套路径；赋值目标保持动态；非表/元表/缺失回退；
  顶层 `local m = require "mod"` 提升（单次副作用、缓存、循环/失败回滚）；linter 普通模式
  stderr 警告、strict 报错。
- 默认关闭字节码兼容：35 个文件确定性 dump 与基线 35/35 一致；Global+ 数值 dump 可被基线加载。
- 微基准：JIT 分支交替 abs/module ~1.41–1.43x；`-joff` math.abs ~1.29x、string.format
  ~1.07x、模块调用 ~1.12–1.15x、交替 ~1.09x。
- 文档 `GLOBAL_PLUS.md` + 8 测试 + 6 fixtures。

### 2.5 Self-hosted SSA VM 原型
- `v3/selfhost/`：纯 Lua 编译器、SSA IR/verifier/dump、可执行 SSA 解释器、builtins 子集、
  stage0→stage1→stage2→stage3 自举/嵌套 VM2；无 C 源码修改。
- 验证：host default == host `-joff`；stage0..3 × {default, `-joff`} 输出一致；stage2
  编译器 IR 固定点 **253,443 字节一致**；10 个测试。
- “SSA 稍慢”量化：`numloop(100k)` 每迭代 5 IR 指令 + 7 PHI 槽 + 3 块进入，PHI 占动态
  微操作约 **58%**；保守 all-active-vars PHI 有冗余。原型整体相对 host `-joff` 33–140x、
  相对 JIT 92–439x，主要来自纯 Lua 解释器成本，不应外推为成熟 SSA VM 最终倍率。

### 2.6 JIT Fallback / NYI 治理
- `jit.util.stats()` / `statsreset()` + 可选 `LUAJIT_JITSTATS=1` teardown 统计。
- 新录制：`math.fmod`、`string.format("%s")` 原语、`table.insert(t,pos,v)`（`lj_tab_insert`）、
  无 upvalue `BC_FNEW`、`BC_UCLO`；修正 `lj_opt_mem.c` 写屏障。
- 实测 `-jv` 基线 57 trace events/48 abort（全 FNEW NYI）→ 新 JITSTATS started=34/
  compiled=20/aborted=14（仅剩 FNEW=14）。微基准：fmod 1.27x、format `%s` 2.88x、
  table.insert 1.17x。
- 故意保留的 fallback（本地 upvalue FNEW/UCLO、非十进制 tonumber、math.frexp、
  patterns/table.sort/remove、coroutine、print）记录于 `JIT_FALLBACK.md`。

### 2.7 FFI Completion（部分）
- 64 位位段：`CTBSZ_MAX=64`、GCC x86-64 兼容布局、packed overhang (`CTBF_OVER`)、
  读写/RMW、>32 位 boxing、JIT I64/U64 录制，overhang trace 安全 abort；issue #951 场景通过。
- Partial 128 位整数：转换/cast/十进制 tostring/比较/加减乘/一元负；不支持运算显式报错并回退解释器。
- 测试：`ffi_bitfield64.lua`、`ffi_bitfield64_jit.lua`、`ffi_int128.lua` 默认/`-joff` 通过；
  `-jv` 确认位段 trace 编译与 int128 fallback；文档 `FFI_V3.md`。

### 2.8 Instrumentation / Debugging（有限子集）
- `src/lj_introspect.{c,h}`：`debug.vmstate/vmstats`、`jit.util.vmstats`、扩展 `funcinfo`
  (`nojit`/`hasbreakpoints`/`trace`)；C ABI `luaJIT_getvmstats` / `luaJIT_vmstats`；
  低开销 `objects=false`；新增函数通过 debug metatable `__index` 暴露以保持 `pairs(debug)` 兼容。
- Assert dump：`lj_err_assert`/`assert`、`debug.setassertdump/getassertdump`、
  `LUAJIT_ASSERT_DUMP`，默认关闭；覆盖 coroutine/深栈/无 debug info/错误递归/JIT UA。
- 源码行断点：`debug.setbreakpoint/getbreakpoint/getbreakpoints/clearbreakpoints`；
  `PROTO_NOJIT` + trace flush + 解释器行检查，清除后恢复 JIT，与 hook/coroutine/tail call 共存。
- 文档 `VM_INTROSPECTION.md` + 3 测试（默认/`-joff`）。

## 3. 最终集成验证（`/workspace/luajit3/integ`）

### 构建
- `make clean && make -j2`（宿主 Docker builder `owbuild-builder:bookworm`, gcc 12.2.0）
  成功且无警告。集成时给 `src/Makefile` 增加生成的 header 对所有目标对象的依赖，
  修复干净树上并行 make 可能抢先生成头文件的竞态。
- 所有测试/基准严格串行、单进程、`timeout` 保护；输出均校验。

### 正确性/套件
- Arena `luajit3_test/test.lua`：**11 passed, 0 failed, 0 skipped**（集成二进制默认/`-joff`）。
- `test/v3/`：**28 个脚本 × 默认 + -joff = 56/56 通过**（syntax 5、pattern 3、gc 6、
  global 8、instr 3、ffi 3）。
- `v3/tests/jit_*.lua`：3 个 × default/`-joff` 全部通过（telemetry 输出按模式不同为预期）。
- Selfhost `v3/selfhost/run_tests.sh`：host default/`-joff` + stage0..3 全部通过，
  stage2 fixed point 253,443 bytes。
- `luajit2_test/test.lua`：**508 passed**（JIT；`-joff` 386 passed）。
- `lua5.1_test/all.lua`：在 `gc.lua` 既有 finalizer/GC 断言处失败，与 `v3-base`/官方参考
  二进制同点（本环境既有 baseline 问题，非本次改动回归）。
- 新增 C API smoke（GC 限额/meminfo/memprofile）、ASan/UBSan pattern 测试、
  `LUAJIT_USE_SYSMALLOC` GC 测试均通过。
- 统一门禁：`./v3/scripts/gate.sh ./src/luajit` 全通过（`V3_CHECK_LJ2=1`；默认包含
  selfhost、JIT tests、6 基准 default+`-joff`、test/v3 双模式）。

### 六标准基准（3 轮串行交替中位数，ms；输出全部精确匹配）
| 基准 | base JIT | new JIT | 比值 | base `-joff` | new `-joff` | 比值 |
|---|---:|---:|---:|---:|---:|---:|
| spectral-norm | 177 | 177 | 1.000 | 2989 | 2981 | 0.997 |
| n-body | 133 | 134 | 1.008 | 813 | 822 | 1.011 |
| mandelbrot | 215 | 215 | 1.000 | 1027 | 1027 | 1.000 |
| fannkuch-redux | 833 | 848 | 1.018 | 3568 | 3518 | 0.986 |
| binary-trees | 477 | 487 | 1.021 | 621 | 645 | 1.039 |
| nsieve | 160 | 159 | 0.994 | 367 | 364 | 0.992 |
- 除 binary-trees 约 +2% JIT / +4% `-joff`（与 GC recent 追踪/额外记账/加固相关，仍在
  小样本噪声与可接受范围）外均在约 ±2% 内；所有输出与基线完全一致。
- 期望输出：spectral-norm `0.361967397`；n-body `-0.169075164 -0.169092782`；
  mandelbrot `571628`；fannkuch-redux `38 73196`；binary-trees `32767 163830`；nsieve `98610`。

## 4. 与 #1092 的差距 / 诚实边界

- **完整 XI-SSA 统一 C 引擎/替换官方 VM**：未完成，属于长期大工程。本仓库给出纯 Lua
  SSA IR/解释器/自举原型与量化，以及官方 trace JIT 减少 fallback 的实测改进；不声称已替换
  官方 C 解释器/JIT。
- **自托管淘汰手写 `*.dasc`**：未完成；原型仍运行在宿主 LuaJIT 之上，未覆盖完整 GC/
  coroutine/io/os/debug/ffi，builtins 为子集。
- **Syntax**：新 opcode 暂未录制 trace（`PROTO_NOJIT` 解释器路径），仅 x64 DynASM；
  named vararg 每次调用分配新表；扩展 dump 旧加载器不兼容（由 flag 拒绝）。
- **Pattern**：未提供可选 pattern JIT；无回溯引用用例复杂度有界（最坏多项式）；backref
  预算可能比无界旧实现更早返回 `pattern too complex`（为 ReDoS 防护有意行为）；
  `balanced`/`cache_churn` 微基准略慢；malloc 缓冲不计入 Lua GC 内存。
- **GC**：是 API/计量/加固扩展，不是完整新 GC；紧急 GC 不执行 finalizer/不收缩栈/字符串表；
  binary-trees 有约 2–4% 开销；`string.rep` 对超 int32 次数报错为有意行为加固。
- **Global+**：默认关闭，仅显式开关；同一 chunk 读写在加载期快照语义；任意表/函数绑定
  不支持 `string.dump`/`-b`（优雅报错）；非 x64 的 `BC_KCDATA` 动态标记未交叉编译验证。
- **FFI**：128 位仍缺除法/取模/幂/位运算/位段/C call ABI/callback/JIT IR；packed overhang
  位段 trace abort；#27/#28/#29/#57 未做。
- **Instrumentation**：断点为源码行级解释器检查（启用时有全局行 dispatch 开销），不是
  机器码补丁；assert dump 默认关闭；自省 schema 为新增实验 API。
- **JIT**：仍是官方 trace JIT 增强，不是新 JIT；部分 fallback（本地 upvalue 闭包、
  非 dec tonumber、patterns、table.sort/remove、coroutine 等）有意保留并记录。
- **尚未开展**：#1092 中 Compile-Time Evaluation、Extensible Compiler、序列化器（JSON 等）、
  现代架构基线（x64-v3 / ARM64+Crypto / RV64 RVA23）新后端、完整 ARM64/RV64 移植。
- **构建/验证环境**：当前开发容器升级后无本地 gcc/make，本报告所有构建/测试均在宿主机
  Docker builder 容器（挂载 `/workspace`）执行；Lua 5.1 官方套件在本环境的既有失败
  （`gc.lua` finalizer 断言）在基线上同样存在，未计入通过项。

## 5. 复现命令

在有 `gcc`/`make` 的环境（或挂载 `/workspace` 的 Docker builder 容器）中：

```sh
cd /workspace/luajit3/integ
make clean && make -j2
./v3/scripts/gate.sh ./src/luajit
V3_CHECK_LJ2=1 ./v3/scripts/gate.sh ./src/luajit   # 含 LuaJIT2 508 套件
V3_CHECK_PERF=1 ./v3/scripts/gate.sh ./src/luajit  # 打印 6 基准单轮粗略耗时
```

`V3_CHECK_SELFHOST=0` 可跳过约 20s 的自举测试；`V3_CHECK_51=1` 可选但本环境会报既有
baseline 失败。各任务分支和集成分支均仅在本地 git refs（`v3/*`、`v3-integ`），未 push。
