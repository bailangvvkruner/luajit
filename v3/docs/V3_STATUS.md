# LuaJIT v3 想法落地状态与总报告（2026-12-26，第二轮审计/修复/原型已集成）

本文汇总基于官方 LuaJIT 2.1 HEAD（`b82d612`）落实 Mike Pall / #1092 LuaJIT 3.0
构想的全部本地实验分支与集成分支 `v3-integ`。所有工作均使用官方 C + DynASM + Lua
代码库与目录/风格；未使用 Rust（此前 Rust 尝试已归档、未继续）。未伪造官方
“LuaJIT 3.0”版本号；所有新增行为均为实验分支/开关语义。

## 1. 分支与提交

| 分支 | 最终提交 | 内容 |
|---|---|---|
| `v3-base` | `b82d612` | 官方 LuaJIT 2.1 HEAD 基线 |
| `v3/selfhost` | `893e524` | 纯 Lua SSA 编译器/IR verifier/解释器/builtins/stage0–3 bootstrap |
| `v3/jit` | `f1dfd0f` | JIT fallback telemetry + 扩展录制覆盖减少 NYI 回退 |
| `v3/instr` | `b023890` | VM 自省 C/Lua API、assert dump、源码行断点 |
| `v3/ffi` | `36e5894` | 64 位位段 + partial 128 位整数 |
| `v3/gc` | `3525cdc` | 分配器限额/C API、辅助内存计量与 pacing、meminfo/memprofile、加固 |
| `v3/syntax` | `d2a028c` | `//`/`//=`/`__idiv`、位运算元方法、复合赋值第三参 `true`、命名 vararg `...name` |
| `v3/global` | `e97b2b7` | 可选 Global+ 加载期绑定、顶层 require 提升、linter |
| `v3/pattern` | `97ebdba` | 有界 memoized Lua pattern 引擎重写（防 ReDoS/缓存/低分配） |
| `v3/fix-sh-core` | `342823f` | selfhost 赋值求值序、vararg 上下文、步长 0、比较元方法、IR verifier、错误行号/帧上限 |
| `v3/fix-sh-lib` | `9bd738c` | selfhost table/format/pattern 库语义、guest 错误格式、无 host 路径泄漏 |
| `v3/fix-ffi-pattern` | `338f976` | 128 位转换/对齐/ABI 防护、packed 位段 JIT 安全、pattern 预算/溢出修复 |
| `v3/fix-jit` | `abd6cb0` | JIT stats 每状态隔离、`//`/复合运算录制、dump flags/flag overlap 修复 |
| `v3/fix-gc-global-instr` | `a432830` | GC 限额/紧急 GC/mcode、Global+ 路径边界与 rollback、assertdump 每 VM 隔离 |
| `v3/fix-core-arch` | `47d8820` | 非 x64 新 opcode 实现、GC tag 偏移、PROTO flags/dump 校验、Global+ no-FFI |
| `v3/feature-serializer` | `ecad677` | 确定性纯 Lua JSON 原型 + `lj_serialize.c` 畸形计数加固 |
| `v3/feature-ctfe` | `b8b04da` | 沙箱化 CTFE 原型（纯 Lua，限制/超时/内存/序列化） |
| `v3/feature-tooling` | `3887b00` | 可移植 gate、ci/crossbuild/asan 脚本、GitHub workflow 模板与文档 |
| `v3-integ` | 最终集成提交 | 以上全部合并 + 文档/门禁/构建/ARM padding/no-FFI/最终验证 |

集成工作树：`/workspace/luajit3/integ`；持久仓库：
`/workspace/luajit-arena/repos/LuaJIT_LuaJIT`。详细设计与各组件限制见
`v3/docs/` 下各专题文档（`V3_DESIGN.md`、`selfhost-ssa-report.md`、
`JIT_FALLBACK.md`、`VM_INTROSPECTION.md`、`FFI_V3.md`、`GC_API.md`、
`GLOBAL_PLUS.md`、`PATTERN_REWRITE.md`、`CTFE_PROTOTYPE.md`、
`SERIALIZER_ENVELOPE.md`、`CI_GATE.md`,
以及 `v3/serializer/README.md`、`v3/scripts/README.md`）。

## 2. 已完成能力

### 2.1 Syntax Extensions 与跨架构后端
- `//` / `//=` / `__idiv`，含常量折叠、FFI/cdata 特殊值（除零、`INT64_MIN // -1`）。
- 位运算元方法 `__bnot/__band/__bor/__bxor/__shl/__shr/__sar`，保留数字/`bit.*` 快路径。
- 复合赋值统一为 `BC_COMPOUND`，所有运算符（含 `//=`、位运算、`..=`）调用元方法时第三参为 `true`。
- 命名 vararg `...name`：const 表（数组 1..n + 字段 `n`），支持 nil 计数、方法/短函数/尾调用。
- 新 opcode 追加在既有 opcode 之后保持编号；`BCDUMP_F_EXT` 标记扩展 dump。
  x64 上 `//` 与数值/位运算复合赋值已由 JIT 录制；`..=`、cdata 复合赋值与
  `BC_VARGT` 仍走解释器（`PROTO_NOJIT`），并由 loader 从扩展字节码重建 fallback 标记。
- `BC_IDIV`/`BC_COMPOUND`/`BC_VARGT` 已为 x86/ARM/ARM64/MIPS/MIPS64/PPC DynASM
  后端实现，dispatch 范围拆分修复；`BC_KCDATA` GC tag 偏移按 GC64 选 `+9`/`+5`。
- `PROTO_BITOP` 与闭包计数冲突已移除（dump BITOP/EXT 由递归字节码扫描推导）；
  `PROTO_NOJIT` 不序列化（保持 `string.dump` append-only 语义），loader 重建并传播子原型标记。
- dump loader 校验 opcode 上界/扩展 flag/旧 0x80 legacy 位并安全拒绝畸形 dump。
- 普通源码 dump 与基线一致；Global+ 表/函数常量不再强制 `PROTO_FFI`，`-DLUAJIT_DISABLE_FFI`
  构建可编译并通过 Global+/syntax 关键测试。

### 2.2 Pattern Matching Rewrite
- `src/lib_string.c` 重写：token 编译、快速递归匹配 + 显式栈迭代回退、有界 failed-state memo、
  backref 累计预算、mandatory literal 预过滤、literal match 快路径、per-thread 直接映射缓存、
  静态 class bitmap、大/复杂 pattern 堆回退、有界 aux（8 MiB）。
- ReDoS 防护：无 backref 多项式有界；backref 每调用预算 + `gsub`/`gmatch` 累计工作预算
  （修复子匹配/多次替换绕过预算）；超预算返回兼容 `pattern too complex`。
- 修复 frame 栈溢出检查、TLS 缓存失效时禁用而非共享、`lj_err_callerv` 栈同步。
- 测试：`pattern_semantics.lua` 157 项、`pattern_redos.lua` 30 项、
  `fix_pattern_backref.lua`、`fix_pattern_bounds.lua`（默认/`-joff` 均通过）；
  差分 168 行边界 + 2,500 随机用例/10,000 输出行与基线逐字节一致；ASan/UBSan 下无内存错误。
- 性能：22 项微基准相对基线几何平均 **0.875x JIT / 0.876x `-joff`**（约快 12.5%）；
  牺牲项：`balanced` 约 1.07–1.09x、`cache_churn` 约 1.05x/1.49x。

### 2.3 Garbage Collector
- `collectgarbage` 扩展：`setallocatorlimit` / `getallocatorlimit` / `allocated` /
  `meminfo` / `memprofile`；原 stop/restart/collect/count/step/setpause/setstepmul/isrunning 不变。
- C API（`src/lua.h`）：选项 10–14、`lua_gc_allocated/peak/setallocatorlimit/getallocatorlimit/meminfo` 等。
- 限额超限先紧急全量 GC，再抛可捕获 `not enough memory`；安全点延期、防递归 GC 死锁、
  recent 对象保护；修复 recent 重复/溢出、`gc_recent_grow` 绕过限制、延期紧急 GC flags、
  JIT mcode limit、threshold restore、meminfo/pacing、部分构造对象 GC 安全。
- JIT/FFI callback mcode 纳入 total/peak/GC pacing；profiler 9 类对象 + 9 类 aux 严格一致；
  加固表/缓冲/字符串/trace 溢出、`string.rep` 异常重复次数拒绝；no-FFI 构建兼容。
- 测试：`run_gc_tests.lua` 5/5、`fix_gc_limits.lua`（JIT/`-joff`、普通及
  `LUAJIT_USE_SYSMALLOC`）；C API smoke 通过；文档 `GC_API.md` + `doc/extensions.html`。

### 2.4 Global+ Scope（可选开关）
- CLI `--global-plus` / `--global-plus-strict`、env `LUAJIT_GLOBAL_PLUS`、C API
  `luaJIT_setglobalplus`；默认关闭。
- 加载期快照绑定全局/模块字段/`math.pi`/嵌套路径；赋值目标保持动态；非表/元表/缺失回退；
  顶层 `local m = require "mod"` 提升（单次副作用、缓存、循环/失败回滚，失败时回滚
  `package.loaded` 与绑定状态）；路径向量/长度边界安全报错；require guard 堆化。
- linter 普通模式 stderr 警告、strict 报错；默认关闭字节码兼容：35 个文件确定性 dump
  与基线 35/35 一致；Global+ 数值 dump 可被基线加载。
- 微基准：JIT 分支交替 abs/module ~1.41–1.43x；`-joff` math.abs ~1.29x、string.format
  ~1.07x、模块调用 ~1.12–1.15x、交替 ~1.09x。
- 文档 `GLOBAL_PLUS.md` + 8 测试 + 6 fixtures + `fix_global_plus.lua`。

### 2.5 Self-hosted SSA VM 原型（固定点/codec 增强）
- `v3/selfhost/`：纯 Lua 编译器、SSA IR/verifier/确定性 dump（含行号与确定性数字/字符串
  编码）、版本化确定性二进制 IR codec v1（`ir_codec.lua`）、可执行 SSA 解释器、builtins
  子集、stage0→stage1→stage2→stage3 自举/嵌套 VM2；无 C 源码修改。
- 修复/增强：赋值 LHS 求值序、vararg 上下文检查、数值 for `step=0/-0/NaN`、比较元方法同
  handler 规则、return/break 后语句拒绝、table/format/pattern 库主机语义、运行期错误行号与
  帧上限 (10,000)；IR verifier 严格 proto/debug 字段/行号/资源上限/opcode O+names；codec v1
  覆盖完整 proto/line/子 proto/CLOSURE/多返回/vararg 并有分配前长度/数量/深度/hash/绑定检查；
  `--selfcheck` 校验 `C0==C1p==C2p` 及 opcodes/ir/lib/vm/compiler **全模块 C0/C1/C2 固定点**
  （bytes/hash 运行时动态计算，文档不硬编码）；stage3 由 guest C2 编译 lib/vm/guest 测试并
  构造嵌套 VM2，含 VM0 guest C2 `ir_codec` roundtrip smoke；`--fixedpoint-selftest` 注入
  模块/行号 mutation 负例。
- 验证：host default == host `-joff`；stage0..3 × {default, `-joff`} 输出一致；stage2/3
  per-module + all-module fixedpoint 一致，`--selfcheck` 报 `C0==C1p==C2p fixed point ok`，
  stage3 报 `nested VM2 built`/`guest C2/VM0 ir_codec smoke ok`/`compiler=C2+nestedVM` 且无
  `compiler0`；17 个测试文件（14 guest 差分 + 3 host-only：verifier 60 检查、compiler 负例、
  codec 47 检查）+ 负例，完整 `run_tests.sh` 实测约 245s 串行通过（预算 300s 内）。
- “SSA 稍慢”量化仍适用（此前测量，本轮未重跑基准，性能 relmeasure 待办）：
  `numloop(100k)` 每迭代 5 IR 指令 + 7 PHI 槽 + 3 块进入，PHI 占动态微操作约 **58%**；
  纯 Lua 解释器整体相对 host `-joff` 33–140x、相对 JIT 92–439x，不应外推为成熟 SSA
  VM 最终倍率。

### 2.6 JIT Fallback / NYI 治理
- `jit.util.stats()` / `statsreset()` + 可选 `LUAJIT_JITSTATS=1` teardown 统计；
  JitStats 移至每 `GG_State`（追加在 `recent_fixed` 后，不改变既有字段偏移），支持多 VM 隔离。
- 新录制：`math.fmod`、`string.format("%s")` 原语、`table.insert(t,pos,v)`（`lj_tab_insert`）、
  无 upvalue `BC_FNEW`、`BC_UCLO`、`BC_IDIV`（`IR_DIV`+`IR_FPMATH(FLOOR)`）、
  数值/位运算 `BC_COMPOUND` 与 metamethod 第三参 `true`（含 `rec_mm_arith3`）。
- 修正 `lj_opt_mem.c` 写屏障、`lj_err_callerv` 栈同步、`meta_cat2` GC 前 `L->top` 同步、
  `BC_KCDATA` GC 类型显式映射（`LJ_TRERR_BADTYPE` fallback）。
- 实测 `-jv` 基线 57 trace events/48 abort（全 FNEW NYI）→ JITSTATS started=34/
  compiled=20/aborted=14（仅剩 FNEW=14）。微基准：fmod 1.27x、format `%s` 2.88x、
  table.insert 1.17x。
- 故意保留的 fallback（本地 upvalue FNEW/UCLO、非十进制 tonumber、math.frexp、
  patterns/table.sort/remove、coroutine、print、`..=`/cdata 复合/`BC_VARGT`）记录于
  `JIT_FALLBACK.md`；测试 `v3/tests/jit_*.lua` 5 个（默认/`-joff`）。

### 2.7 FFI Completion（部分）
- 64 位位段：`CTBSZ_MAX=64`、GCC x86-64 兼容布局、packed overhang (`CTBF_OVER`)、
  读写/RMW、>32 位 boxing、JIT I64/U64 录制，overhang/跨容器访问 trace 安全拒绝；
  issue #951 场景通过。
- Partial 128 位整数：转换/cast/十进制 tostring/比较/加减乘/一元负；修复
  `cconv_num_to_u128` IEEE-754 解码、16 字节对齐（`lj_cdata_newx`）、
  `ccall_ct_has_128` 拒绝按值 128 位 C call、`lj_carith_canbit64` 排除 >8 字节整数；
  不支持运算/ABI 显式报错并回退解释器。
- 测试：`ffi_bitfield64.lua`、`ffi_bitfield64_jit.lua`、`ffi_int128.lua`、
  `fix_ffi_128.lua`、`fix_ffi_bitfield_jit.lua`、`fix_ffi_bitfield_jv.lua`
  默认/`-joff` 通过；文档 `FFI_V3.md`。

### 2.8 Instrumentation / Debugging（有限子集）
- `src/lj_introspect.{c,h}`：`debug.vmstate/vmstats`、`jit.util.vmstats`、扩展 `funcinfo`
  (`nojit`/`hasbreakpoints`/`trace`)；C ABI `luaJIT_getvmstats` / `luaJIT_vmstats`；
  低开销 `objects=false`；新增函数通过 debug metatable `__index` 暴露保持 `pairs(debug)` 兼容。
- Assert dump：`lj_err_assert`/`assert`、`debug.setassertdump/getassertdump`、
  `LUAJIT_ASSERT_DUMP`，默认关闭；修复每 VM 递归 guard、多状态隔离、vmstats 帧/continuation 边界。
- 源码行断点：`debug.setbreakpoint/getbreakpoint/getbreakpoints/clearbreakpoints`；
  `PROTO_NOJIT` + trace flush + 解释器行检查，清除后恢复 JIT，与 hook/coroutine/tail call 共存；
  断点清除/枚举与 flush 竞态修复。
- 文档 `VM_INTROSPECTION.md` + 3 测试 + `fix_instr_limits.lua`（默认/`-joff`）。

### 2.9 新特性原型（来自 #1092 长期清单）
- **Serializer**：`v3/serializer/json.lua` 确定性纯 Lua JSON 编解码（严格 UTF-8/语法、
  array/object 模式、循环/共享引用策略、深度/大小限制、错误格式）；
  `v3/serializer/envelope.lua` 版本化信封 v1（magic `LJ3S`/version/flags/schema/
  length/ADLER-32 校验，默认 `max_payload` 1 MiB，严格拒绝截断/超长/未知版本/
  校验损坏/尾随数据，`try_*` 返回 `nil,error`）；`lj_serialize.c` 保持二进制线格式
  不变并加固解码边界（size_t 剩余长度、dictionary index 溢出、零/不一致 table count）；
  测试 `serializer_json.lua` 1562 checks + `serializer_buffer.lua` 4237 checks +
  `serializer_fuzz.lua` 确定性 PRNG 变异矩阵/CTFE 子集一致性（默认与 `-joff` 输出一致）；
  文档 `v3/serializer/README.md` + `v3/docs/SERIALIZER_ENVELOPE.md`。
- **CTFE**：`v3/ctfe/ctfe.lua` 纯 Lua 沙箱式编译期求值原型（步骤/CPU/递归/内存/字符串/
  输出限制、白名单纯函数、host 字符串元表临时重定向防绕过、资源清理、Lua literal/JSON
  序列化、CLI `-e/--fold/--json/-f`）。支持 v3 语法，但尚未接入 C 编译器/IR/JIT；
  测试 `test/v3/ctfe_core.lua`，文档 `CTFE_PROTOTYPE.md`；其 JSON/literal 与
  `v3.serializer`/信封在支持子集内的一致性由 `serializer_fuzz.lua` 覆盖（未对不支持
  特性或二进制 string.buffer 强行统一）。

### 2.10 工程化 / 可移植 CI / 交叉架构验证
- `v3/scripts/gate.sh` 去除硬编码 arena，支持 `LUAJIT_ARENA`、自动探测、显式
  `V3_BENCH_DIR`/`V3_TESTS_DIR`；缺失外部套件明确 SKIP（`V3_STRICT_EXTERNAL=1` 失败）；
  保留串行/timeout/输出精确校验。
- `ci.sh`（build+gate，`V3_QUICK=1` 等）、`asan.sh`（独立 static ASan+UBSan 构建与关键测试/
  selfhost；记录既有 UBSan 告警，默认容忍）、`crossbuild.sh`（x64 本机、x86 multilib、
  其他 arch clang 预处理 + 32/64-bit host buildvm/`lj_vm.S` 静态 VM 生成；真实源码错误 FAIL）、
  `.github/workflows/v3.yml` 模板、`CI_GATE.md`、`v3/scripts/README.md`。
- ARM32 修复：新增 GCState 扩展后 `DISPATCH_GL(strempty/tmpbuf/tmptv)` 不再满足 ARM
  rotated immediate；`LJ_TARGET_ARM` 在 `global_State` 加 9 字节 padding 使三者偏移为
  2976/2896/2880，可再次编码。
- 验证：`crossbuild.sh` all targets **pass=14 skip=5 fail=0**（x64/x86 全量+smoke，
  arm64/arm/ppc/mips/mips64 静态 dasc/buildvm/`lj_vm.S` 生成通过；无交叉编译器/qemu 的目标
  显式 SKIP 全量运行）；`XCFLAGS=-DLUAJIT_DISABLE_FFI` 全量构建成功并通过 syntax/Global+
  关键测试；`asan.sh` 全量实跑通过（ASan errors=0，UBSan 既有核心告警记录）。

## 3. 最终集成验证（`/workspace/luajit3/integ`）

### 构建
- `make clean && make -j1 && make -j2`（宿主 Docker builder `owbuild-builder:bookworm`,
  gcc 12.2.0）成功；`src/Makefile` 保留生成 header 对所有目标的依赖，修复并行竞态。
- 所有测试/基准严格串行、单进程、`timeout` 保护；输出均校验；未运行 `make depend`
  （`Makefile.dep` 手工维护）。

### 正确性/套件（最终门禁全部通过）
- Arena `luajit3_test/test.lua`：**11 passed, 0 failed, 0 skipped**。
- `test/v3/`：**39 个脚本 × 默认 + -joff = 78/78 通过**
  （syntax 5、pattern 5、gc 7、global 10、instr 4、ffi 6、serializer 2、ctfe 1、
  其它 audit/fix 脚本；总计含 `v3/tests/jit_*.lua` 5 个×2 = 88/88）。
- Selfhost `v3/selfhost/run_tests.sh`：host default/`-joff` + stage0..3 × default/`-joff`
  全部通过（约 4 分钟）；stage2/3 `--selfcheck` 报 `C0==C1p==C2p fixed point ok` 与
  opcodes/ir/lib/vm/compiler 全模块固定点（dump bytes/hash 动态计算，不硬编码），stage3
  运行 guest C2 编译的 lib/vm/测试于嵌套 VM2 并通过 guest codec smoke；17 个测试文件
  + 负例全通过。
- `luajit2_test/test.lua`：**508 passed**（修复了首轮合并后 `lib/string/dump.lua`
  `jit.off` dump 兼容性回归；现全通过）。
- `lua5.1_test/all.lua`：在 `gc.lua` 既有 finalizer/GC 断言处失败，与 `v3-base`/官方参考
  二进制同点（本环境既有 baseline 问题，非本次改动回归）。
- 统一门禁：`V3_CHECK_LJ2=1 ./v3/scripts/gate.sh ./src/luajit` 输出
  **ALL GATE CHECKS PASSED**。
- 交叉验证与 sanitizer：见 2.10；no-FFI 构建与关键测试通过。

### 六标准基准（3 轮串行交替中位数，ms；输出全部精确匹配）
| 基准 | base JIT | new JIT | 比值 | base `-joff` | new `-joff` | 比值 |
|---|---:|---:|---:|---:|---:|---:|
| spectral-norm | 177 | 177 | 1.000 | 2989 | 2981 | 0.997 |
| n-body | 133 | 134 | 1.008 | 813 | 822 | 1.011 |
| mandelbrot | 215 | 215 | 1.000 | 1027 | 1027 | 1.000 |
| fannkuch-redux | 833 | 848 | 1.018 | 3568 | 3518 | 0.986 |
| binary-trees | 477 | 487 | 1.021 | 621 | 645 | 1.039 |
| nsieve | 160 | 159 | 0.994 | 367 | 364 | 0.992 |
- 上表为第一轮集成时 3 轮串行中位数；修复波后最终门禁单轮耗时仍在同量级
  （spectral 177 / n-body 135 / mandelbrot 216 / fannkuch 843 / binary-trees 490 /
  nsieve 161 ms JIT），输出全部精确匹配。
- 期望输出：spectral-norm `0.361967397`；n-body `-0.169075164 -0.169092782`；
  mandelbrot `571628`；fannkuch-redux `38 73196`；binary-trees `32767 163830`；nsieve `98610`。

## 4. 与 #1092 的差距 / 诚实边界

- **完整 XI-SSA 统一 C 引擎/替换官方 VM**：未完成，长期大工程。已给出纯 Lua
  SSA IR/解释器/自举原型与量化，以及官方 trace JIT 减少 fallback 的实测改进；不声称已替换
  官方 C 解释器/JIT。
- **自托管淘汰手写 `*.dasc`**：未完成；原型运行在宿主 LuaJIT 上（host `loadfile`/io/os/
  arg、lib primitives、VM0 为宿主 Lua），无 standalone ELF/C seed/独立 IR loader；全模块
  固定点只证明 C0/C1/C2 对同一源生成相同确定性 IR dump + verifier 通过，codec smoke 的
  verify 仍绑定宿主 `ir0`。未覆盖完整 GC/弱表/coroutine/io/os/debug/ffi/load，builtins 为
  子集；pattern 为有界纯 Lua 回溯、`string.format` 依赖 native primitive（`%s` 不调 guest
  `__tostring`）；v3 语法仅切片（`//`/位运算/复合赋值/命名 vararg/短 lambda 等）；无 guest
  TCO/完整 host re-entry 栈预算，错误仅语句级行号/部分定位（无变量名/完整 traceback），
  `error(msg, level>=2)` 仍降级；NaN sign bit 无法在纯 Lua 5.1 区分。
- **Syntax**：`..=`/cdata 复合赋值/`BC_VARGT` 未录制 trace（走解释器），命名 vararg
  每次调用分配新表；扩展 dump 旧加载器不兼容（由 flag 拒绝）；旧 dump legacy 0x80
  bit 被接受并剥离。非 x64 已静态生成 VM 代码（无 undefined opcode），但无目标
  qemu/交叉运行环境，运行期未验证。
- **Pattern**：未提供可选 pattern JIT；backref/长模式累计预算可能比无界旧实现更早
  返回 `pattern too complex`（为 ReDoS 防护有意行为）；`balanced`/`cache_churn` 微基准
  略慢；malloc 缓冲不计入 Lua GC 内存；selfhost pattern 库是另一套有界递归实现。
- **GC**：是 API/计量/加固扩展，不是完整新 GC；紧急 GC 不执行 finalizer/不收缩栈/字符串表；
  binary-trees 约 2–4% 开销；`string.rep` 超 int32 次数报错为有意加固。
- **Global+**：默认关闭；同一 chunk 读写在加载期快照语义；任意表/函数绑定不支持
  `string.dump`/`-b`（优雅报错）；解析失败仅回滚 `package.loaded`，不撤销加载期模块副作用；
  完整 yield/reentrancy 矩阵未补。
- **FFI**：128 位仍缺除法/取模/幂/位运算/位段/C call ABI/callback/JIT IR；
  packed overhang/跨容器位段 trace abort；#27/#28/#29/#57 未做。
- **Instrumentation**：断点为源码行级解释器检查（启用时有全局行 dispatch 开销），
  不是机器码补丁；assert dump 默认关闭；自省 schema 为新增实验 API。
- **JIT**：仍是官方 trace JIT 增强；显式 `jit.off`/断点的 `PROTO_NOJIT` 不在 dump
  phead 中保留（保持上游 append-only dump 语义，loader 仅重建扩展/vararg fallback）；
  部分 fallback 有意保留并记录。
- **Serializer / CTFE**：均为实验原型。JSON 严格 UTF-8 拒绝任意二进制字符串、无
  streaming/pretty/dict/reference IR；版本化信封是纯 Lua 层（`v3.serializer.envelope`
  包装 JSON/原始 payload），未集成进 C 编译器/IR/`string.buffer`，无跨语言 schema/
  单帧流式 API，ADLER-32 仅完整性非加密认证；`lj_serialize.c` 线格式未版本化/未改格式，
  仅加固解码边界。CTFE 是进程内协作式沙箱，非 OS 级隔离，未接入 C 解析器/IR/JIT，
  无宏语法/依赖图/持久缓存；其自带 JSON/literal 编码与 `v3.serializer.json` 在支持子集
  内做一致性测试，空表/数字格式等差异仍保留。
- **构建/验证环境**：宿主开发容器无 gcc/make，所有构建/测试在 Docker builder 容器执行；
  lua5.1 官方套件既有失败非回归；无跨架构运行期测试（qemu 仅 x86 host）；no-FFI 未跑完整门禁。
- **长期未做**：x64-v3 / ARM64+Crypto / RV64 RVA23 新后端、完整 ARM64/RV64 运行时移植、
  完整 Extensible Compiler、Pattern JIT、mcode 断点、GC finalizer/shrink 重新设计、
  完整跨架构 CI 运行期矩阵。

## 5. 复现命令

在有 `gcc`/`make` 的环境（或挂载 `/workspace` 的 Docker builder 容器）中：

```sh
cd /workspace/luajit3/integ
make clean && make -j1 && make -j2
V3_CHECK_LJ2=1 ./v3/scripts/gate.sh ./src/luajit      # 全门禁（含 LuaJIT2 508）
./v3/scripts/ci.sh                                    # build + gate（可 V3_QUICK=1）
./v3/scripts/crossbuild.sh                            # 跨架构静态/本机构建验证
./v3/scripts/asan.sh                                  # ASan+UBSan 独立构建与关键测试
make clean && make -j1 XCFLAGS=-DLUAJIT_DISABLE_FFI    # no-FFI 构建（之后记得重编默认）
```

`V3_CHECK_SELFHOST=0` 可跳过约 4 分钟自举测试（含全模块固定点/codec/stage3 VM2）；
`V3_CHECK_51=1` 可选但本环境会报既有
baseline 失败。所有分支（`v3/*`、`v3-integ`）已推送到组织仓库
`https://github.com/bailangvvkruner/luajit`（remote `org`），未推送上游官方仓库。
