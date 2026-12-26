# LuaJIT v3 Experimental（#1092 方向实验 + XI-SSA M0 核心切片）

本仓库基于官方 **LuaJIT 2.1 HEAD（`b82d612`）** 的 C + DynASM + Lua 代码库，
按 Mike Pall 的 LuaJIT 3.0（#1092）方向做了多分支实验、审查、修复与集成。
没有使用 Rust，也没有修改上游官方仓库；**不声称是已发布的官方 “LuaJIT 3.0”**，
不伪造版本号，所有新增语法/语义/API 均按实验分支、可选开关或原型提供，默认行为
保持官方 LuaJIT 2.1 兼容。

当前默认分支：**`v3-integ`**（本 README 位于仓库根目录；完整细节见
[`v3/README.md`](v3/README.md) 与 [`v3/docs/V3_STATUS.md`](v3/docs/V3_STATUS.md)）。

## 当前状态

- 集成分支：`v3-integ`
- 代码集成提交：`9af9291`（含 XI-SSA M0 与 UBSan 修复；之后为文档/收尾提交）
- 所有新增强/修复分支与最终 `v3-integ` 已推送到组织仓库
  <https://github.com/bailangvvkruner/luajit>（未推送上游仓库）
- 最终门禁、构建矩阵、交叉构建与 ASan 验证均在 Docker 构建器中严格串行执行

## 本轮合并的新分支

- `v3/enhance-selfhost-syntax` — selfhost v3 语法切片（`//`、位运算、复合赋值、命名 vararg、短 lambda）
- `v3/fix-critical2` — 非 x64 位运算元方法修复；bcread 畸形 dump 校验 + compat 矩阵
- `v3/enhance-ffi128-ops` — 可移植 128 位位运算/移位/除模/floor-div
- `v3/enhance-selfbuild-fixedpoint` — 确定性行号 dump、版本化 IR codec v1、全模块固定点、stage3 C2/VM2
- `v3/enhance-tooling-repro` — 构建复现、依赖/ARM 断言、matrix/asan/crossbuild/doc_check 门禁
- `v3/enhance-jit-frontier` — `..=`、`table.remove`、非十进制 `tonumber(s,base)` 录制与 fallback budget
- `v3/enhance-selfhost-phi` — PHI 剪枝/转发、VM PHI plan 缓存、frame 常量共享
- `v3/enhance-pattern-ctfe-accounting` — pattern 堆缓冲 GC 记账、CTFE 确定性内存/大小预算
- `v3/enhance-gc-matrix` — finalizer/vmevent 捕获 OOM 后 GC flags 恢复 + GC matrix 测试
- `v3/enhance-serializer-envelope` — serializer 版本化信封 v1、C decoder 加固、确定性 fuzz 矩阵
- `v3/enhance-selfhost-tco` — selfhost `TAILCALL` 帧复用、全局 `host_depth`/`max_reentry=256`、内部路径过滤
- `v3/docs-final-sync` — 新增/同步 v3 文档、过期声明修正、`doc_check.sh` 0 failures
- `v3/core-xi-ssa` — **核心 XI-SSA M0**：字节码→CFG-SSA/PHI/verifier + 无字节码 C 解释器、`require("jit.xi").compile` 标量数值/布尔子集、独立 12207 检查差分 harness

另有早期 19 个基础/修复/特性分支（`v3/selfhost`、`v3/jit`、`v3/ffi`、`v3/gc`、
`v3/syntax`、`v3/pattern`、`v3/global`、`v3/instr`、`v3-base` 等）保留在同一
组织仓库中；完整提交表见 [`v3/docs/V3_STATUS.md`](v3/docs/V3_STATUS.md) §1。

## 关键新增能力

### 核心：XI-SSA M0 可执行统一 IR（`v3/core-xi-ssa`）
- **自发起点**：在官方 C 代码库中加入 `src/lj_xi.h` / `lj_xi_lower.c` / `lj_xi.c`，
  实现先做字节码白名单校验→CFG/支配树/dominance-frontier PHI 插入→不可变 packed SSA IR。
- **可执行**：无字节码 C 解释器直接在 Lua 栈 `TValue` 槽上执行块/PHI 并行复制；
  `require("jit.xi").compile(fn)` 返回 C wrapper，数值参数路径只执行 XI，非数值/缺失参数在
  任何副作用前按原参数/原结果回退原函数；`xi.stats()`/`statsreset()` 可观测。
- **验证**：verifier 校验布局/CFG/支配/SSA 唯一性/PHI 支配与参数/标量类型；`_verify_selftest`
  覆盖畸形模板负例；独立差分 harness `test/v3/xi_ssa_diff.lua` **12207 checks** default/`-joff`
  全通过；`test/v3/xi_ssa_m0.lua` 两模式通过；dump 前后字节不变。
- **诚实范围**：仅 M0 标量子集（固定数值参数、number/boolean/nil 局部与常量、
  ADD/SUB/MUL/DIV/MOD/UNM/NOT/比较/MOV/K*、`if`/`while`/`repeat`/`break`/`and`/`or`
  及 PHI）；**不是完整 #1092 XI-SSA**：无 calls/tables/strings/globals/upvalues/varargs/
  multiple return/metamethod/FFI/coroutine、无 deopt/XI 序列化/JIT 统一/VM 替换；
  `GCproto` 增加一个不进入 dump 的 sidecar 指针。详见 `v3/docs/XI_SSA_M0.md` 与
  `v3/docs/XI_SSA_PROOF.md`。

### Selfhost SSA / TCO 原型
- 纯 Lua 编译器、SSA IR、verifier、确定性逐指令/终结符行号 dump；
- 版本化确定性二进制 IR codec v1；
- stage0–3 自举与 **opcodes/ir/lib/vm/compiler 全模块 C0/C1/C2 固定点**；
- stage3 使用 guest C2 编译 `lib.lua`/`vm.lua`，构造嵌套 VM2 并运行 guest codec smoke；
- PHI 剪枝/转发、VM 惰性 PHI 前驱计划缓存、frame 常量共享；
- v3 语法切片：`//`、`& | ~ << >> ~>>`、复合赋值、命名 vararg `...name`、短 lambda；
- **TCO**：`TAILCALL` 帧复用，支持 50k/100k 尾递归、互尾递归、多返回、vararg、
  方法调用、`__call`；括号截断 `return (f())` 保持非尾；
- 全局 `host_depth`/`max_reentry=256` 重入预算与 pcall 错误恢复；内部
  `vm.lua`/`lib.lua` 路径过滤，错误后 VM 可继续使用；
- 测试 `19_stack_tco.lua`、`14_verifier_bad_ir.lua`（64 checks）、
  `17_ir_codec.lua`（49 checks）。

### JIT frontier
- 录制 `..=`、`table.remove`（1/2 参 fast function）、非十进制 `tonumber(s, base)`；
- 每 `GG_State` 的 `jit.util.stats/statsreset`、`LUAJIT_JITSTATS`；
- `v3/tests/jit_fallback_budget.lua` 断言热循环零意外 fallback 与边界计数。

### 跨架构 / FFI
- 修复非 x64 后端 `vmeta_bitop` 忽略元方法返回值的问题；x86-32 multilib 运行验证；
- 可移植 128 位 `& | ~ << >> ~>> / % //`（无 `__int128`，半字实现；shift 0..127、
  除零/符号/129-bit carry 边界；`LJLIB_REC` 标注与错误帧）；
- bcread malformed dump 加固（帧/寄存器/子 op/NOJIT/VARGT 校验）与 `dump_compat` 矩阵。

### GC / Pattern / CTFE / Serializer
- finalizer/vmevent 捕获 OOM 后恢复 `gc_busy/limit_busy/no_shrink/no_finalize/limit_bypass`；
  `gc_matrix.lua` 覆盖 weak/finalizer/复活/allocator limits/emergency GC/meminfo/options；
- pattern 堆缓冲全部走 GC allocator 记账与 `lj_mem_free`，无裸 malloc/free；
- CTFE 确定性内存/大小预算（`ctfe_memory.lua` 112 checks）；
- serializer Lua 层版本化信封 v1（`LJ3S` magic/version/schema/长度/ADLER-32），
  C 解码器边界加固，确定性 fuzz 矩阵（envelope/JSON/buffer/CTFE）。

### 工具链 / 文档
- `v3/scripts/{gate,ci,matrix,crossbuild,asan,doc_check}.sh`；
- `matrix.sh` 覆盖 default/no-FFI/GC64；`gate.sh` 串行、超时、输出校验；
- `.github/workflows/v3.yml`、构建版本 `.relver` 真实 commit epoch、Makefile 依赖屏障；
- 新增 `v3/README.md`，同步 `V3_STATUS.md`/`V3_DESIGN.md`/`CI_GATE.md`/各专题文档，
  `doc_check.sh` 0 failures。

## 最终验证结果

全部在 Docker 构建器 `owbuild-builder:bookworm` 中严格串行（全局 flock）执行；
日志保存在开发环境 `/workspace/luajit3/{gate_final2,matrix_final2,crossbuild_final2,asan_final2}.log`。

- **Core XI-SSA M0 新增远程验证**（192.168.10.183 Docker，串行）：clean build
  `LuaJIT 2.1.1798306810`（无 warning）；`test/v3/xi_ssa_m0.lua` 与独立
  `test/v3/xi_ssa_diff.lua`（12207 checks）default/`-joff` 全通过；完整
  `test/v3/run.sh` **48×2=96 次调用 RC=0**；`luajit2_test` **508 passed**；
  `luajit3_test` **11 passed**；UBSan 独立审查发现的 `argcur==0` 时 NULL
  `memset(...,0)` 已修复（`87ed571`）。
- **历史基线 Clean build**：`make clean && make -j1` 成功；`LuaJIT 2.1.1798294709`（非 `ROLLING`）。
- **Full gate**：`V3_CHECK_LJ2=1 V3_CHECK_SELFHOST=1 V3_CHECK_BENCH=1 V3_CHECK_DOCS=1 V3_STRICT_EXTERNAL=1`
  输出 **`ALL GATE CHECKS PASSED`**（RC=0）：
  - arena `luajit3_test`：**11 passed, 0 failed**
  - 6 标准基准 default/`-joff` 输出精确匹配（spectral-norm `0.361967397`、
    n-body `-0.169075164 -0.169092782`、mandelbrot `571628`、
    fannkuch-redux `38 73196`、binary-trees `32767 163830`、nsieve `98610`）
  - `v3/tests/jit_*.lua`：**9×2 = 18/18** 通过
  - selfhost：**19 文件**（16 guest + 3 host-only），`ALL SELFHOST TESTS PASSED`
    （约 469s）；host 391 行 default==`-joff`；stage0..3 双模式一致；全模块固定点、
    stage3 `compiler=C2+nestedVM`、guest codec smoke、TCO/reentry 全部通过
  - `test/v3/*.lua`（当时 46×2=92/92；加入 XI 后当前为 **48×2=96/96**）通过（默认 vs `-joff` 逐字节一致）
  - `luajit2_test`：**508 passed**
  - `doc_check.sh`：**failures=0**
- **Matrix**（default/noffi/gc64）：**pass=60 skip=3 fail=0**
- **Crossbuild**：**pass=14 skip=5 fail=0**（x64/x86 全量+smoke；
  arm64/arm/ppc/mips/mips64 静态 dasc/buildvm/lj_vm.S 生成通过，缺交叉工具链项明确 SKIP）
- **ASan/UBSan（当前 XI 树 `9af9291`，CI 口径跳过慢 selfhost）**：**ASAN/UBSAN CHECKS PASSED**，
  49 文件×2 模式共 99 PASS，无 ASan/LSan 错误；1624 行既有 core recover-mode UBSan
  诊断按默认容忍（`lj_xi*` 0 条；已修复 NULL `memset` 的 UBSan 问题）。
- **ASan/UBSan（历史 46 脚本树）**：95 PASS，1467 行既有 recover-mode UBSan（无 ASan/LSan）

## 构建与测试

前置：Linux、`bash`、GNU `make`、C 编译器（`gcc`/`clang`）、coreutils `timeout`、
`git`（或预先写入数值 `.relver`）。

```sh
# 从仓库根目录构建
make clean && make -j"${V3_JOBS:-2}"
./src/luajit -v

# 最小正确性门禁（缺少外部 arena/bench 时 SKIP）
V3_CHECK_BENCH=0 V3_CHECK_LJ3=0 V3_CHECK_LJ2=0 V3_CHECK_51=0 \
  ./v3/scripts/gate.sh ./src/luajit

# 常用脚本
./v3/scripts/ci.sh --quick     # 快速 CI 冒烟
./v3/scripts/gate.sh ./src/luajit
./v3/scripts/matrix.sh         # default/no-FFI/GC64 构建矩阵
./v3/scripts/crossbuild.sh     # 交叉/静态 VM 构建检查
./v3/scripts/asan.sh           # ASan/UBSan 独立构建与关键测试
./v3/scripts/doc_check.sh      # 文档一致性检查
```

在共享构建机上请自行用 `flock` + `timeout` 包裹所有构建/测试/基准命令；仓库内
脚本本身串行执行。门禁环境变量（`V3_CHECK_*`、`V3_SELFHOST_TIMEOUT=300`、
`V3_SELFHOST_WRAP_TIMEOUT=900` 等）详见 [`v3/docs/CI_GATE.md`](v3/docs/CI_GATE.md)
与 [`v3/scripts/README.md`](v3/scripts/README.md)。

## 文档索引

| 文档 | 内容 |
|---|---|
| [`v3/README.md`](v3/README.md) | v3 实验树入口、文件/分支架构、特性矩阵、快速开始 |
| [`v3/docs/V3_STATUS.md`](v3/docs/V3_STATUS.md) | 完整分支表、能力/验证结果、与 #1092 的差距与诚实边界 |
| [`v3/docs/XI_SSA_M0.md`](v3/docs/XI_SSA_M0.md) / [`v3/docs/XI_SSA_PROOF.md`](v3/docs/XI_SSA_PROOF.md) | XI-SSA M0 可执行统一 IR API/子集/限制与独立可证伪验证协议 |
| [`v3/docs/V3_DESIGN.md`](v3/docs/V3_DESIGN.md) | 设计约束与长期架构边界 |
| [`v3/selfhost/README.md`](v3/selfhost/README.md) | Selfhost SSA VM/编译器/TCO 原型说明 |
| [`v3/docs/selfhost-ssa-report.md`](v3/docs/selfhost-ssa-report.md) | Selfhost 设计、固定点、实测与限制报告 |
| [`v3/docs/CI_GATE.md`](v3/docs/CI_GATE.md) / [`v3/scripts/README.md`](v3/scripts/README.md) | 门禁/CI/工具链与可复现构建 |
| [`v3/docs/JIT_FALLBACK.md`](v3/docs/JIT_FALLBACK.md) | JIT telemetry 与 fallback 治理 |
| [`v3/docs/FFI_V3.md`](v3/docs/FFI_V3.md) | 64 位位段与 128 位 FFI 扩展 |
| [`v3/docs/GC_API.md`](v3/docs/GC_API.md) | GC 限额/计量/分析 API |
| [`v3/docs/PATTERN_REWRITE.md`](v3/docs/PATTERN_REWRITE.md) | 有界 memoized pattern 引擎与内存记账 |
| [`v3/docs/CTFE_PROTOTYPE.md`](v3/docs/CTFE_PROTOTYPE.md) | CTFE 沙箱与资源预算原型 |
| [`v3/serializer/README.md`](v3/serializer/README.md) / [`v3/docs/SERIALIZER_ENVELOPE.md`](v3/docs/SERIALIZER_ENVELOPE.md) | Serializer JSON/信封 v1 与 C 解码器加固 |
| [`v3/docs/GLOBAL_PLUS.md`](v3/docs/GLOBAL_PLUS.md) | 可选 Global+ 加载期绑定 |
| [`v3/docs/VM_INTROSPECTION.md`](v3/docs/VM_INTROSPECTION.md) | VM 自省/assert dump/源码行断点 |

## 诚实边界 / 长期未做

- **完整 XI-SSA 统一 C 引擎/官方 VM 替换、自托管淘汰手写 `*.dasc`**：仅完成
  XI-SSA M0 垂直切片（可选字节码→CFG-SSA sidecar + 标量 C 解释器 + 精确回退）；
  完整统一所有层级、XI 序列化、JIT/VM 替换、calls/tables/strings/GC 对象/FFI/
  coroutine/deopt/真实 Lua frame 语义均未做。selfhost 仍是纯 Lua hosted 原型，依赖
  宿主 LuaJIT `loadfile`/io/os/arg、VM0 与 lib primitives；无 standalone ELF/C seed/
  独立 IR loader；嵌套 VM2 受 VM0 性能限制（stage3 约 105/178s）；builtins/GC/弱表/
  coroutine/io/os/debug/ffi/load/`string.dump` 不完整；缺完整 traceback/变量名/
  `error(level>=2)` 语义；v3 语法仅切片；codec verify smoke 绑定 host `ir0`；
  TCO 仅支持 `return f()` 形式。
- **跨架构运行期**：仅 x64（default/no-FFI/GC64）和 x86-32 multilib 运行验证；
  arm/arm64/ppc/mips/mips64 仅静态生成验证，缺完整 qemu 交叉运行；
  x64-v3/ARM64 Crypto/RV64 RVA23 新后端未做；legacy `vm_x86` 不在支持矩阵。
- **JIT**：仍为官方 trace JIT 增强；治理回退仍有局部 upvalue FNEW/UCLO、
  `math.frexp`、pattern 函数、`table.sort`、coroutine、`print`、`BC_VARGT`、
  cdata/128 位复合等；无 Pattern JIT、无 mcode 断点补丁。
- **FFI**：128 位 `^`/`bit.*`/位段/完整 by-value ABI/callback/专用 JIT IR 未做。
- **Pattern/CTFE/Serializer**：pattern 未做可选 JIT；CTFE 是进程内协作沙箱，
  未接入 C 编译器/IR/JIT；serializer 信封仅 Lua 层，C wire format 未版本化/流式/schema，
  ADLER-32 非加密；JSON 严格 UTF-8 拒二进制。
- **其它**：`lua5.1_test` 存在既有 baseline `gc.lua` finalizer 失败（与官方参考同点，
  非回归）；no-FFI 仅矩阵 smoke 非全量；Makefile.dep 手工维护；跨架构 CI 运行期矩阵
  与性能阈值未做。

更完整清单见 [`v3/docs/V3_STATUS.md`](v3/docs/V3_STATUS.md) §4。
