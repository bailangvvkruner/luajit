# LuaJIT 3.0 想法落地设计（官方 LuaJIT 代码库，C + DynASM + Lua）

本文记录基于**官方 LuaJIT 2.1 HEAD**（`b82d612`，已包含 v3.0 语法 backport）
落实 Mike Pall 对 LuaJIT 3.0 / #1092 构想的工程路线与**当前集成基线
`v3-integ` `74d3e9a4`（M8 merge `17008d55` + W3 cleanup correction merge `2b186c5e` + lead docs `1693ccd5` + G2d merge `9c0b8763` + G4 docs cleanup merge `74d3e9a4` + lead docs；含 Stage B 实验删除、XI-SSA M0–M8 与独立验证；非 #1092
共识；旧后端已删除，仅 x64 GC64 + provisional arm64）；ARM64 QEMU 运行期
验证分支 `v3/qemu-arm64-runtime`（基于 `9990ca23`，代码修复 `f6fbcfe1`）仅为
历史/冻结的 provisional arm64 记录、非当前 x64 核心能力** 的
实际状态。实现遵循官方代码库（C99 + DynASM + Lua，官方 Makefile/目录/风格），
不使用 Rust。

入口与完整清单：见 [`../README.md`](../README.md)（功能矩阵/构建/兼容性/文档
索引）与 [`V3_STATUS.md`](V3_STATUS.md)（分支提交表、测试计数、验证结果
provenance、长期差距）。各专题细节见 `v3/docs/*.md`、组件 README 与
`doc/extensions.html`。

## 1. Mike Pall 的核心权衡

Mike Pall 对 v3.0 的 SSA 解释器有直接说明：

- **基于 SSA 的解释器会稍慢一些**：每次赋值/临时变量都要分配 SSA 槽位，
  指令调度开销更高，尤其控制流与 PHI 节点处理。
- **但 JIT 编译器会聪明得多**，远不依赖回退到解释器。LuaJIT 2 的 trace JIT
  遇到无法优化的 NYI 路径时性能会“断崖式”回退；v3.0 目标是用更强 JIT
  大幅减少这种回退。

因此落地目标：

1. 解释器与编译器共享语义/IR 的路线：在官方代码上先做可运行的 SSA IR +
   可执行 SSA 解释器原型（`v3/selfhost`，纯 Lua），量化“稍慢”与自举/固定点，
   为 XI-SSA 统一 IR 建立可验证基线；不声称已替换官方 C 引擎。
2. 以减少 JIT 回退为硬指标：在官方 trace JIT 上增加每状态 telemetry，扩展
   录制覆盖并给出 fallback budget 门禁（`v3/docs/JIT_FALLBACK.md` +
   `v3/tests/jit_*.lua`）。
3. 补齐 #1092 可独立落地的能力：v3-only 语法/元方法、防 ReDoS 的 Lua patterns
   重写与内存记账、GC 限额/计量/加固/GC 矩阵、Global+ 可选作用域、FFI 64 位
   位段与 128 位受限运算、调试/自省、CTFE/serializer 原型与工具链。
4. 默认兼容：不破坏 Lua 5.1/2.1 既有语义；v3 行为用官方 v3 语义或明确开关；
   Global+ 默认关闭；普通字节码/dump 保持兼容，扩展 dump 由 `BCDUMP_F_EXT`
   标记并由 loader 严格校验。

## 2. #1092 Scope 与当前落地映射（早期 scope 基线 `eebe86b`；当前集成状态/计数见 `V3_STATUS.md` 顶部与 §3）

| #1092 分组 | 原始目标摘要 | 当前落地状态 | 文档 / 入口 |
|---|---|---|---|
| Syntax Extensions (#1475) | 2.1 HEAD 已 backport 位运算/`! && || !=`/`?:`/`?.`/`??`/复合赋值/`continue`/`const`/短函数/数字下划线/空语句/行号指令；未 backport：位运算元方法、`//`、复合赋值元方法第三参、命名 vararg | **已完成 C 扩展**：`//`/`//=`/`__idiv`、位运算元方法、复合赋值（含 `..=`，第三参 `true`）、命名 vararg `...name`及常量折叠/cdata/错误语义。扩展 opcode 经 `BCDUMP_F_EXT` 门控；x64 JIT 录制 `//`、数值/位运算复合赋值与 `..=`，`BC_VARGT` 保留 `PROTO_NOJIT`，cdata/128 位复合运算安全回退；dump loader 加固并新增 `dump_compat.lua` 矩阵；`PROTO_BITOP` 已移除（旧 0x80 legacy 位接受并剥离），`PROTO_NOJIT` 不序列化 | `doc/extensions.html`、`JIT_FALLBACK.md`、`test/v3/test_*.lua`、`dump_compat.lua` |
| Pattern Matching Rewrite | 仅 Lua patterns；解释/一次性/动态都快；避免分配；防 ReDoS；可选 JIT | **已完成重写 + 内存记账**：token 编译、快速递归+显式栈迭代、有界 dense memo/runlen/DSU、backref/gsub 累计预算、mandatory literal/快路径、TLS 直接映射缓存、堆回退；pattern workspace/memo/DSU/frame/堆缓冲经 GC allocator 记账（`collectgarbage`/limit/emergency GC 可见，无 raw malloc/free）；新增 `pattern_memory.lua`。未做可选 pattern JIT | `PATTERN_REWRITE.md` |
| Garbage Collector | 公共分配器限额 API、分配器加固、辅助内存计入 pacing、内存 profiler | **已完成 API/计量/加固扩展**：`collectgarbage`/C API 限额与 `allocated`/`meminfo`/`memprofile`、JIT/FFI mcode 与 9 类对象/9 类 aux 计量、紧急 GC 保护、边界加固；finalizer/vmevent 捕获 OOM 后恢复 GC 临时 flags；新增 `gc_matrix.lua` 覆盖弱表/finalizer/限额/紧急 GC/meminfo/options。不是新 GC 算法 | `GC_API.md`、`test/v3/gc_*.lua`、`doc/extensions.html` |
| Repurpose Global+ Scope | 可选加载期绑定模块方法；干掉 `local abs = math.abs`；暴露拼写错误；顶层 `require` 提升 | **已完成可选功能（默认关闭）**：`--global-plus`/`--global-plus-strict`/`LUAJIT_GLOBAL_PLUS`/`luaJIT_setglobalplus`、加载期快照绑定、安全 require 提升/回滚、linter；默认关闭字节码兼容。表/函数 GC 常量用动态 `BC_KCDATA` tag，不再强制 `PROTO_FFI`；只有真实 cdata 常量设置 `PROTO_FFI`。测试子进程传播 `-joff`/`V3_JIT_MODE` | `GLOBAL_PLUS.md`、`test/v3/global_plus_*.lua` |
| Self-hosted VM | VM/builtins 用 Lua 写；淘汰手写 `*.dasc`；避免解释器/编译器语义不一致；bootstrap | **纯 Lua 原型（base 增强）**：编译器、SSA IR/verifier、确定性带行号 metadata dump、版本化确定性二进制 IR codec v1（`ir_codec.lua`）、可执行 SSA 解释器、builtins 子集、stage0→3 自举、全模块（opcodes/ir/lib/vm/compiler）C0/C1/C2 固定点、stage3 guest C2 编译 lib/vm/测试并构造嵌套 VM2、PHI 剪枝/转发、VM PHI plan 缓存、frame 常量共享、v3 语法切片（`//`/位运算/复合赋值/命名 vararg/短 lambda）。**19 个测试文件（16 guest 差分 + 3 host-only）**，含 `TAILCALL` 尾调用帧复用、全局 `host_depth`/`max_reentry=256` 重入预算与 `19_stack_tco.lua`；host default == `-joff` + stage0..3 双模式一致。限制：纯 Lua 原型仍依赖宿主 LuaJIT driver/loadfile/io/os/lib primitives/VM0，无独立 IR loader/自举固定点；**另有 seed M0a/M0b 独立垂直切片**：M0a（`v3/core-seed-m0`，历史/归档）为 `v3/kernel/` 自有堆/GC/roots + 构建期 `ssa2c.lua` 生成 guest-specialized CFG C，独立 ELF 仅链接 libc，H-S1–H-S8 144 checks PASS；M0b（`v3/core-seed-m0b`，当前默认）为通用数据驱动 C VM 引擎 + 确定性 guest IR 数据，支持多函数/调用帧/PHI/0/1/2+ 返回/闭包/可变 upvalue/递归 cap 256/表字符串，9 custom guests 共用同一 normalized 引擎代码，H-T1–H-T8 366 checks PASS，ELF 仅 libc；但两者均非官方字节码 VM/固定点，构建期仍依赖宿主 generator/verifier/oracle，IR 子集窄、无外部 loader、x86-64 only、STW GC 无 write barrier/weak/finalizer，未淘汰 `dasc`；builtins/GC/coroutine/io/os/debug/ffi/load 不完整；错误仅语句级行号/部分定位、缺完整 traceback/变量名；嵌套 VM2 性能仍受 VM0 限制；v3 语法仅切片 | `selfhost/README.md`、`selfhost-ssa-report.md`、`SELFHOST_SEED_M0.md`、`SELFHOST_SEED_M0_PROOF.md`、`SELFHOST_SEED_M0B.md`、`SELFHOST_SEED_M0B_PROOF.md` |
| JIT-Compiler Enhancements | 减少 deopt/NYI 回退、allocation sinking 等 | **已增强官方 trace JIT**：每 `GG_State` 的 `jit.util.stats/statsreset`/`LUAJIT_JITSTATS`；录制 `math.fmod`、`string.format("%s")`、`table.insert(t,pos,v)`、无局部 upvalue 的 `FNEW`、`UCLO`、`//`、数值/位运算复合、`..=`、`table.remove`（1/2 参）、非十进制 `tonumber(s,base)`；`v3/tests/jit_fallback_budget.lua` 断言热循环零意外 fallback 与 NaN/non-string 边界计数。仍有本地 upvalue FNEW/UCLO、`math.frexp`、pattern 函数、`table.sort`、coroutine、`print`、`BC_VARGT`、cdata/128 位复合等治理回退 | `JIT_FALLBACK.md`、`v3/tests/jit_*.lua`（9 个） |
| Unified IR (XI-SSA) | 所有层级统一、可执行 IR | **M0–M8 核心切片（M5–M8 已验证合并）**：`src/lj_xi*` 实现 opt-in per-function bytecode→CFG-SSA/PHI/verifier + 无字节码 C 解释器（M0 数值/布尔标量；M1 一般 `TValue`/字符串 proto KGc 索引/局部表 `TNEW`/`TDUP`/原始表读写/入口与运行时 guard/安全 mid-run 回退/`lj_gc_barriert` 写屏障；M2 `LXIR_VERSION=3` 只读 upvalue 活值、严格 XI-to-XI 嵌套固定参数调用/安全 abort 一次原调用者、固定多返回 RET0/RET1/RETN、递归 cap 64）；Preload 工具切片实现显式 `xi.dump`/`xi.preload` canonical `XIB1` format 2 blob（LE、CRC-32、canonical 模板表/字节码原型指纹、严格解码+`lj_xi_verify`+re-lowering provenance），不改 M2 stats/`string.dump`；独立 13410 + 8442 + 5262 checks 差分 harness、H1–H18 与 H19–H27 验证、preload 测试双模式。M3–M8 在同一 `LXIR_VERSION=4`/format 2 上扩展 opt-in `xi.jit.compile` closed loop root-trace 切片：M3 numeric loop（`XI_SSA_M3_PROOF.md`），M4 read-only table loads（`TGETS`/`TGETB`/numeric-key `TGETV`、metatable-null guard、table-PC snapshots、raw `lj_record_idx`；`XI_SSA_M4_PROOF.md`），M5 closed acyclic branch/PHI 前置覆盖（冻结 `0768bdbf`/verifier `a66eb404`；非实测收益证明，`XI_SSA_M5_PROOF.md`），M6 effect-safe raw table stores（冻结 `8d9f006a`/verifier `8c7693c0`，merge `17a87fff`；guard-before-effect/post-store snapshots、`table_store_loop` accepted trace；`XI_SSA_M6_PROOF.md`），M7 bounded numeric-string arithmetic coercion（冻结 `defa2d93`/verifier `86a39224`，merge `aaff9a1c`；official `lj_strscan_num`/`lj_vm_foldarith`、guarded `IR_STRTO`、exact arithmetic-PC snapshots；`XI_SSA_M7_PROOF.md`），M8 effect-free outer + pure numeric helper call（冻结 `b9129a08`/verifier PASS `5414d086`，merge `17008d55`；runtime frame `SLOAD`/guarded `UREFC`/`ULOAD`/`EQ` dynamic closure guard、official arithmetic IR、noneligible effectful/call wrapper entry fallback 无 replay；`XI_SSA_M8_PROOF.md`）。M9 冻结 W2 候选 `bddb91d5`（tree `e605ab9b`，base `fc35335e`）在独立验证分支 `v3/x64-m9-verify` 与 W3 独立 harness 合并，仅针对 lead 批准候选 #4 的 `table_alloc_loop` body-local `TNEW` fixed-array raw-access loop JIT；仅 `src/lj_xi_lower.c`/`src/lj_xi_jit.c` 改动，保持 `LXIR_VERSION=4`/`XIB1` format 2/flags/serializer 与 M8 拒绝字面量；独立远程验证结果见 `XI_SSA_M9_PROOF.md`/`coord/x64/m9_verify_track.md`（未获 lead 合并前不进入 `v3-integ`）。**M8 仅解决 isolated effect-free pure-helper shape；未完成**完整 XI-SSA 统一/自动持久化/JIT 统一/VM 替换/globals/varargs/closures/upvalue 写/多结果 CALL/CALLM/尾调用/RETM/输入表写/metamethod 执行/#4 per-iteration allocation/GC escape/#5 string CAT/LEN/#2 通用 call-frame/whole-call deopt/侧 trace 与完整 JIT/deopt/VM 替换；`v3/selfhost` IR 仍是独立 Lua 原型 | `XI_SSA_M0.md`、`XI_SSA_PROOF.md`、`XI_SSA_M1.md`、`XI_SSA_M1_PROOF.md`、`XI_SSA_M2.md`、`XI_SSA_M2_PROOF.md`、`XI_SSA_PRELOAD.md`、`XI_SSA_PRELOAD_PROOF.md`、`XI_SSA_M3.md`、`XI_SSA_M3_PROOF.md`、`XI_SSA_M4.md`、`XI_SSA_M4_PROOF.md`、`XI_SSA_M5.md`、`XI_SSA_M5_PROOF.md`、`XI_SSA_M6.md`、`XI_SSA_M6_PROOF.md`、`XI_SSA_M7.md`、`XI_SSA_M7_PROOF.md`、`XI_SSA_M8.md`、`XI_SSA_M8_PROOF.md`、`selfhost-ssa-report.md` |
| FFI Completion | 64 位位段、128 位类型等 | **部分完成**：64 位位段（GCC x86-64 布局、packed overhang 安全 abort、JIT I64/U64 录制）+ 128 位受限运算：转换/比较/十进制表示/加减乘/一元负、位运算 `&`/`|`/二元与一元 `~`、移位 `<<`/`>>`/`~>>`、整数 `/`/`%`/`//`（除零/移位范围/符号与 min/-1 语义）；仍不支持 `^` 幂、`bit.*` 对 128 位、128 位位段、按值 128 位 C ABI/callback、专门 128 位 JIT IR；#27/#28/#29/#57 未做 | `FFI_V3.md`、`test/v3/ffi_*.lua`、`test_ffi128_ops.lua` |
| Instrumentation / Debugging | VM 自省公共 API、断言 dump、快速断点 | **有限子集**：`lj_introspect.{c,h}`、`debug.vmstate/vmstats`/`jit.util.vmstats`、C ABI `luaJIT_getvmstats`、扩展 `funcinfo`、assert dump（默认关）、源码行断点（解释器行检查 + `PROTO_NOJIT` + trace flush，不是 mcode 补丁）；4 个 instr 相关测试 | `VM_INTROSPECTION.md`、`test/v3/instr_*.lua` |
| Compile-Time Evaluation / Serializers | 范围 TBD；编译器模块化、JSON 等 | **实验原型**：纯 Lua 确定性 JSON `v3/serializer/json.lua`、版本化/ADLER-32 校验信封 v1 `v3/serializer/envelope.lua`（magic `LJ3S`、单帧、`max_payload` 1 MiB 默认、严格拒绝截断/尾随/未知版本/校验损坏），C `lj_serialize.c` 保持线格式不变并加固解码边界；`serializer_fuzz.lua` 确定性变异/一致性矩阵。`v3/ctfe/ctfe.lua` 沙箱求值（步骤/CPU/深度/内存/字符串/输出限制、白名单纯函数、host string 元表临时重定向、资源清理、Lua literal/JSON 序列化、确定性序列化内存/大小预算、CLI `-e/--fold/--json/-f`），支持 v3 语法但未接入 C 编译器/IR/JIT，不是 OS 级隔离；`ctfe_memory.lua` 覆盖内存预算。CTFE 自带编码与 serializer 在支持子集内一致性测试，差异（空表/数字格式）保留 | `SERIALIZER_ENVELOPE.md`、`serializer/README.md`、`CTFE_PROTOTYPE.md`、`ctfe/README.md` |
| Tooling / Reproducibility / CI | 可移植门禁/交叉构建/ASan | **已加固**：`gate.sh`（无硬编码 arena、串行/timeout/输出校验、`V3_CHECK_*`、`V3_QUICK`、子进程 JIT 模式传播）、`ci.sh`、`asan.sh`（独立 static ASan+UBSan、扩展测试选择、默认 leak off、`ASAN_DETECT_LEAKS`/`V3_ASAN_STRICT_UB`）、`matrix.sh`（default/noffi/gc64 独立副本 + 版本/运行时 flags smoke；`LUAJIT_DISABLE_GC64` 不在支持矩阵）、`crossbuild.sh`（Stage B 默认 `x64 arm64`；obsolete `EXPECTED-REMOVED`、`rv64` `EXPECTED-UNIMPLEMENTED`，`LUAJIT_ALLOW_OBSOLETE_TARGET=1` 被忽略、不恢复已删除后端；旧全目标结果 `pass=14 skip=5 fail=0` 为历史记录）、`doc_check.sh`（必需文档 + 过期声明扫描，当前 0 failures）、workflow 模板（含 `platform-policy` job，cross-arch 矩阵 x64/arm64）；`platform_policy.sh`/`test_platform_policy.sh` 与 `v3/platform_baseline.tsv` 政策 manifest（Stage C 追加 capability 占位字段、fail-closed 11 字段 schema 校验、从 manifest 派生的 capabilities 与只读前置探测）；`Makefile.dep` 手工补齐缺失依赖（未跑 `make depend`）、Build log 版本检查（历史 ARM32 dispatch padding 断言已随 Stage B 删除 obsolete 后端一并移除）。当前 Stage B 实测：policy tests **72 PASS**（含 obsolete 文件删除/保留审计与 `override_rejected`；Stage C 历史 70 checks、初始候选 55 checks、Stage A 历史 36 checks）、crossbuild 默认 **pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0**（安装 ARM64 交叉工具链后 **pass=4 skip=0 fail=0**）、matrix **pass=60 skip=3 fail=0**；obsolete x86/arm/ppc/mips/mips64 后端文件已删除，仅保留 x64 GC64 + provisional arm64；x64-v3/ARM64+Crypto/RV64 新后端未实现（均 `implemented=0`）；历史/冻结的 ARM64 QEMU 运行期验证分支 `v3/qemu-arm64-runtime` 记录 clean ARM64 build、`run.sh` 58×2=116 RC=0、M0–M4/preload 差分与同树 x64 回归 116/116（`ARM64_QEMU_VALIDATION.md`；非当前 x64 核心能力，x64-first 期间冻结），RV64 仍未验证 | `CI_GATE.md`、`scripts/README.md`、`PLATFORM_BASELINE.md`、`../README.md` |

## 3. 验证与基准原则（当前基线）

- 构建：从仓库根 `make clean && make -j2`，产物 `src/luajit`；隔离副本由
  `asan.sh`/`crossbuild.sh`/`matrix.sh` 物化数值 `.relver` 并拒绝 `ROLLING`。
- 正确性门禁：`gate.sh` 串行、每进程/外层 timeout、输出校验；外部 arena
  `luajit3_test` 11/11、`luajit2_test` 508（报告值，按 `V3_CHECK_LJ2=1`）、
  `lua5.1_test` 既有 baseline `gc.lua` 失败，非本次回归。
- 当前 W3 M9 verifier combined-tree 文件计数（base `fc35335e` + 冻结 W2 `xi_ssa_m9.lua`/`XI_SSA_M9.md` + verifier `xi_ssa_m9_diff.lua`；独立结果见 `XI_SSA_M9_PROOF.md`；候选单独计数 67/21/65/134/68×2=136；历史已验证 M8 合并树 66/20/64/132/67×2=134，历史候选单独 65/19/63/130/66×2=132；历史已验 M7 合并树 64/18/62/128/65×2=130，独立 proof 见 `XI_SSA_M7_PROOF.md`，M6 独立 proof 见 `XI_SSA_M6_PROOF.md`，M8 独立 proof 见 `XI_SSA_M8_PROOF.md`）：
  `test/v3/*.lua` **68** 个（默认门禁 68×default/`-joff` =
  136 次调用；`V3_CHECK_INTERNAL_BENCH=0`/quick 跳过 2 个内部基准后 66×2 = 132；
  其中 `run_gc_tests.lua` 为包装器；含 22 个 XI 测试；
  ASan selector 69 文件×2=138；历史 M8 合并树为 66/20/64/132/67×2=134，历史 M7 树计数为 64/18/62/128/65×2=130，历史 M6 树计数为 62/16/60/124/63×2=126）。`v3/tests/jit_*.lua` **9** 个×默认/`-joff`；selfhost **19** 个测试文件
  （16 guest + 3 host-only，含 `19_stack_tco.lua`）。确定性测试比较 default 与 `-joff` 输出，排除
  `pattern_redos.lua` 与两个计时基准。
- benchmark：`test/v3/pattern_bench.lua`、`global_plus_microbench.lua` 与外部
  六标准基准的数值是各分支/首轮集成的历史测量（串行、输出精确匹配），不是本次
  docs pass 重跑结果；如实标注 provenance，不外推为稳定阈值。C1 9-workload
  证据/排名与 G2b/G2c 低负载共享主机指示性 timing 见 `coord/x64/bench.md` /
  `X64_BENCH_BASELINE.md`；指示性数据不作 speedup/C4/default/quiet-host 声明。
- docs pass 本身只运行 `doc_check.sh` 与 shell 语法检查，不执行构建/测试/
  benchmark；各合并分支的定向测试结果见 `V3_STATUS.md` 与 coord 报告。

## 3b. M9 verifier combined candidate（frozen；W3 独立验证）

- 分支 `v3/x64-m9-verify` 基于 `fc35335e`，已合入冻结 W2 候选 `bddb91d5a8564d6f7a1a071219d33ab090d0a456`（tree `e605ab9b9c1df94f765ccb109b88d6fd1d80e501`），保留候选 blob；W2 pre-S2 probe/addendum 与冻结 gate 值已由 W3 审计，独立 remote 验证结果记录于 `v3/docs/XI_SSA_M9_PROOF.md` 与 `coord/x64/m9_verify_track.md`。
- 批准范围仅候选 #4：不改 `table_alloc_loop`，body-local `XI_OP_TNEW` + fixed-key array raw stores/reads，官方 `IR_TNEW`/官方优化器/allocator/sink/snapshot/GC/patch 机制；out-of-scope 包括 TDUP body、动态/string/hash keys、未触及字段读取、逃逸/嵌套表/调用/metamethod/upvalue/GC-valued stores/M6–M8 扩展与任何 format/version/flags/serializer/core 变化（生产源仅 `src/lj_xi_lower.c`/`src/lj_xi_jit.c` 改动）。
- gate 精确值已按 W2 pre-S2 probe addendum 冻结于 `v3/verify_m9/gate_values.txt`（`loop_patch_pc=5`、`tnew_pc=6`、stores `7,9`、reads `10,12`、`ir=32`/`nk=12`/`mcode=410`/`exit=10`/`snapshot=10`/`loop=1`/`phi=5`/`tnew=2`/`aref=4`/`aload=0`/`astore=4`），审计 fail-closed；不实体放宽。
- 共享 docs 当前计数为 combined M9 68/22/66/136/ASan 69 文件×2=138（候选单独 67/21/65/134/68×2=136）；M8 历史 66/20/64/132/67×2=134。

## 4. 诚实边界

- 官方 LuaJIT 3.0 尚无公开完整实现/版本号；本仓库是跟随官方代码与 Mike Pall
  设计的实验集合，不声称官方 3.0 发布或完整重写。
- 自托管 VM 原型性能显著慢于 C VM，是设计验证与 bootstrap 演示，不是生产替换；
  seed M0a/M0b 已提供不链接宿主 LuaJIT 的独立 ELF 与自有 kernel/GC/roots 垂直切片，
  M0b 进一步实现通用数据驱动 IR VM、调用帧/多返回/闭包/upvalue，M0c 提供可选外部
  `VmProgram` 验证 loader；但仍非完整 guest 官方字节码 VM/自举固定点且未淘汰 `dasc`；
  仍缺完整 official-bytecode loader（M0c 仅外部 VmProgram loader，非官方字节码 VM）、
  builtins/GC/coroutine/io/os/debug/ffi/load；guest TCO/host-reentry 预算已实现，
  仍缺完整 traceback/变量名、完整 v3 语法/错误元数据。
- 平台基线政策 Stage B+C（`v3/platform_baseline.tsv`、`platform_policy.sh`）删除 obsolete x86/arm/ppc/mips/mips64 VM/DynASM/emitter/disassembler 后端与 host buildvm 分支、裁剪核心条件编译到 x64+arm64；默认拒绝旧目标与 legacy non-GC64 x64（`LUAJIT_ALLOW_OBSOLETE_TARGET=1` 不再恢复已删除后端），crossbuild/CI 裁为 x64/arm64，obsolete/rv64 诚实计为 `EXPECTED-REMOVED`/`EXPECTED-UNIMPLEMENTED`；Stage C 保留 fail-closed manifest schema 校验、manifest 派生 capabilities、只读 x64-v3/ARM64 Crypto/RV64 RVA23 前置探测与 `implemented=0` non-claim；x64-v3/ARM64+Crypto/RV64 RVA23 新后端仍未实现；provisional arm64 后端仅有历史/冻结的 QEMU user-mode 运行期验证记录（`v3/docs/ARM64_QEMU_VALIDATION.md`；非物理硬件、非 ARM64 Crypto 后端、非当前 x64 核心能力），RV64 未构建/未验证；x64-first 期间 ARM64/RV64/selfhost seed/Stage B–C 扩展冻结；实验方向，不是 #1092 共识。
- 完整 XI-SSA 统一 C 解释器+JIT、跨架构运行期支持（M0–M8 仍为 opt-in closed slices：标量/真值/局部表/只读 upvalue/固定调用/多返回 + M3 numeric loop、M4 read-only table loads、M5 branch/PHI 前置覆盖、M6 raw table stores、M7 bounded numeric-string coercion、M8 仅 effect-free outer + pure numeric helper isolated shape；仍未完成 #2 通用 call-frame/whole-call deopt、#4 per-iteration allocation/GC escape、#5 string CAT/LEN、globals/upvalue 写/metamethod trace ops/侧 trace；x64 远程验证 + 历史/冻结 ARM64 QEMU M0–M4 差分记录，RV64 未验证）、x64-v3/ARM64 Crypto/RV64 新后端、完整 128 位 ABI/callback/JIT IR、Pattern JIT、mcode 断点、新 GC 算法、完整 CTFE/宏编译器和 C 侧 serializer 信封/流式/schema 仍属长期工作，详见 `V3_STATUS.md` 与
  `../README.md` 的 gaps 列表。
- Global+、CTFE、serializer envelope、selfhost 等默认不改变普通 LuaJIT 2.1
  行为；扩展 dump/新增 API/原型均有明确开关、flag 或模块边界与文档限制。
