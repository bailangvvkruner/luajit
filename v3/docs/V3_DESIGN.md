# LuaJIT 3.0 想法落地设计（官方 LuaJIT 代码库，C + DynASM + Lua）

本文记录基于**官方 LuaJIT 2.1 HEAD**（`b82d612`，已包含 v3.0 语法 backport）落实 Mike Pall 对 LuaJIT 3.0 / #1092 构想的工程路线。实现遵循官方代码库（C99 + DynASM + Lua，官方 Makefile/目录/风格），不再使用 Rust 实现。

## 1. Mike Pall 的核心权衡（用户特别强调）

Mike Pall 对 v3.0 的 SSA 解释器有直接说明：

- **基于 SSA 的解释器会稍慢一些**：每次赋值/临时变量都要分配 SSA 槽位，指令调度开销更高，尤其控制流与 PHI 节点处理。
- **但 JIT 编译器会聪明得多**，远不依赖回退到解释器。LuaJIT 2 的 trace JIT 遇到无法优化的 NYI 路径时性能会“断崖式”回退；v3.0 目标是用更强 JIT 大幅减少这种回退。

因此落地目标：

1. 解释器与编译器共享语义/IR 的路线：在官方代码上先做可运行的 SSA IR + 可执行 SSA 解释器原型（`v3/selfhost`），量化“稍慢”，为 XI-SSA 统一 IR 建立可验证基线。
2. 以减少 JIT 回退为硬指标：在官方 trace JIT 上实测 trace abort/NYI 原因，扩展录制/优化/汇编覆盖，给出执行器回退下降与性能数据（`v3/docs/JIT_FALLBACK.md` + `v3/tests/jit_*`）。
3. 补齐 #1092 可独立落地的能力：v3-only 语法/元方法、防 ReDoS 的 Lua patterns 重写、GC 限额/profiler/加固、Global+ 可选作用域、自托管 VM 原型、调试/自省等。
4. 默认兼容：不破坏 Lua 5.1/2.1 既有语义、arena `luajit3_test` 11/11、6 标准基准输出与性能；新语义用明确开关或官方 v3 语义（仅对原本非法语法/明确 v3-only 行为扩展）。

## 2. #1092 Scope 与落地映射

| #1092 分组 | 原始目标摘要 | 官方 LuaJIT 落地 |
|---|---|---|
| Syntax Extensions (#1475) | 2.1 HEAD 已 backport 位运算/`! && || !=`/`?:`/`?.`/`??`/复合赋值/`continue`/`const`/短函数/数字下划线/空语句/行号指令；未 backport：位运算元方法、`//`、复合赋值元方法第三参、命名 vararg | `v3/syntax`：在官方 C 前端/字节码/VM/JIT 实现 `//`/`//=`/`__idiv`、位运算元方法、复合赋值 `__op(a,b,true)`、命名 vararg `...name` 及 cdata/常量折叠/错误处理；保持 11/11 |
| Pattern Matching Rewrite | 仅 Lua patterns；解释/一次性/动态都快；避免分配；防 ReDoS；可选 JIT | `v3/pattern`：重写 `src/lib_string.c` pattern 引擎（memoized/有界执行、低分配、动态缓存），全语义差分与对抗基准 |
| Garbage Collector | 公共分配器限额 API、分配器加固、辅助内存计入 pacing、内存 profiler | `v3/gc`：`collectgarbage`/C API 限额、活跃/峰值/辅助内存计量与 pacing、meminfo/memprofile、alloc 边界加固与 OOM 受控错误 |
| Repurpose Global+ Scope | 可选加载期绑定模块方法；干掉 `local abs = math.abs`；暴露拼写错误；顶层 `require` 提升 | `v3/global`：`--global-plus` 可选模式，加载期解析全局/模块字段到常量槽、require 提升与 linter 警告/严格错误 |
| Self-hosted VM | VM/builtins 用 Lua 写；淘汰手写 `*.dasc`；避免解释器/编译器语义不一致；bootstrap | `v3/selfhost`：纯 Lua 编译器 + SSA IR + 可执行 SSA 解释器 + builtins 子集 + stage0→stage1(→stage2) 自举原型；语义差分与性能/开销量化 |
| JIT-Compiler Enhancements | 减少 deopt/NYI 回退、allocation sinking 等 | `v3/jit`：官方 trace JIT telemetry、实测热点 abort/NYI、扩展 record/fold/asm 覆盖减少回退；`v3/docs/JIT_FALLBACK.md` |
| Unified IR (XI-SSA) | 所有层级统一、可执行 IR | 自托管原型中的 SSA IR + verifier + dump + 解释器作为第一阶段；官方 C trace JIT 的 IR 分析/减少回退作为第二阶段；完整替换官方引擎属于长期路线，不虚报完成 |
| FFI Completion | 64 位位段、128 位类型等 | 作为后续里程碑；语法任务中先保证 `//`/位运算 cdata 语义正确（含 luajit3 FFI 测试可用项） |
| Instrumentation / Debugging | VM 自省公共 API、断言 dump、快速断点 | 后续阶段；先在 JIT/GC/图案/语法任务中提供可选统计与诊断输出 |
| Compile-Time Evaluation / Extensible Compiler / Serializers | 范围 TBD；编译器模块化、JSON 等 | 后续阶段；SSA IR/verifier 设计保持可扩展 |

## 3. 验证与基准原则

- 构建：`cd <worktree> && make -j2`，产物 `src/luajit`；改 `lj_bc.h`/`lj_arch.h` 等需重新编译确认。
- 正确性门禁：arena `luajit3_test/test.lua` 11/11；6 标准基准默认 JIT 与 `-joff` 输出严格匹配；`lua5.1_test`/`luajit2_test` 相关回归；各任务新增 `v3/tests`。
- 基准严格串行、同轮交替、多轮取最小，输出校验通过才计入；对比基线 `/tmp/lj3_base/src/luajit`，报告噪声与文件/轮次。
- 不 push 到 GitHub，不打印凭据；所有修改在本地实验分支，最后主 agent 在 `/tmp/lj3_v3` 集成并跑统一门禁。

## 4. 诚实边界

- 官方 LuaJIT 3.0 尚无公开实现/版本号；本仓库是跟随官方代码与 Mike Pall 设计的实验分支，不声称官方 3.0 发布或完整重写。
- 自托管 VM 原型性能显著慢于 C VM，是设计验证与 bootstrap 演示，不是生产替换。
- 完整 XI-SSA 统一解释器+JIT、全部 FFI 补完、机器码断点补丁、ARM64/RV64 新后端等属于长期工作；阶段成果与未完成项在状态文档中明确列出。
