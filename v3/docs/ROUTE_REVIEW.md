# LuaJIT v3 路线审查与参考索引（ROUTE_REVIEW）

> **Historical route-audit snapshot（历史路线审计快照）**：本文审查的是 `v3-integ` 基线 `9990ca23`、M0–M4 范围的历史树；以下 §1–§5 与 §6 原列表保留原审计内容与结论，不代表 post-M9 当前树。
>
> **Current post-M9 fix status pointer（当前状态指针）**：当前 `v3-integ` = `dc189f47d7340bf5aa8f89f91df15afed0b82e92`（tree `d5c1ba4a577fc8dbcedbccf73a8dcdf7b505c1ee`；lead 将 `v3/x64-postm9-fix-verify` final `25aad098`（tree `d5c1ba4a`）`--no-ff` 合入，W2 candidate `75deb7cc`（tree `930f9a3a`）六 blob 逐字节一致，W3 merge candidate `986077d0`（tree `7a275029`），base `4b43a13d`（tree `7a088af5`）；post-M9 correctness fix CORE-01/03/08+BLD-02 已验证合并；docs closeout 在其上；org refs 见 `coord/lsremote_org.txt`）。历史 audit2/lead docs 合并头 `7e19cc44`/`4b43a13d`、历史 M9 合并头 `a2b7c0db`（tree `911e5f9e`；W2 `bddb91d5`、W3 PASS `d1ffb97d`、merge candidate `82036f62`、lead remote `luajit3_m9_integ` PASS）保留为历史。M0–M9 已验证/合并（M5 为前置验证切片；M6 table-store、M7 coercion、M8 仅 effect-free outer + pure-helper isolated `call_helper_loop` shape；M9 仅 bounded #4 body-local fresh `TNEW` plain fixed-array loop，`hbits==0`/fixed in-capacity keys/straight-line numeric loop/preceding-store forwarding，`table_alloc_loop.lua` 未改，source boundary `fc35335e..a2b7c0db` 仅 `src/lj_xi_jit.c` +169/-11 与 `src/lj_xi_lower.c` +325/-28，`LXIR_VERSION=4`/`XIB1` format 2/flags/serializer 与 M8 reject literals 不变，proof `XI_SSA_M9_PROOF.md` SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962` `STATUS=PASS`）；post-M9 correctness fix 包括 CORE-01 共享 `lj_record_emit_checkhook_guard`（`LUAJIT_ENABLE_CHECKHOOK` 下 snapshot #0 后、PHI/body 前；默认构建不变）、CORE-03 NaN GT/GE unordered via `lj_ir_numcmp`、CORE-08 仅删冗余 `lj_xi_jit.c:1125-1126`、BLD-02 手工 `Makefile.dep` 依赖；W3 proof `XI_SSA_POSTM9_FIX_PROOF.md` `STATUS=PASS` SHA `fade0e97...`、manifest 26/26 checks 62/0、checkhook gate 18/0+probe 10/0、strict UBSan XI 54 ub0/all-probe 133 ub0、optional ASan/repeat/stress/full run.sh 未跑。**M10** general #2 call-frame/whole-call fallback-deopt pre-S2 probe 在 baseline `4b43a13d` FAIL（`coord/x64/m10_pre_s2_probe.md`；无 general call frame、whole-call restart、traceback extra wrapper frame、hooks parity fail、无 positive GC/frame evidence）；lead `DEFER_RTE02_IMPLEMENTATION`：不启动 S1/S2（`lj_xi*`-only 边界）、不替换窄模板、M8/M9 冻结；未来 #2 需新 explicit core-boundary plan 或单独审查 Option A virtual-frame 设计 + 更强 probe；下一步 CP3 verifier consolidation/B1 metadata/C4 pre-registration（模板未填）；当前剩余 blocker 为 #2 通用 call-frame/whole-call fallback-deopt（暂缓）、#4 通用 alloc/GC-escape（M9 仅 bounded slice）、#5 string CAT/LEN；C4/C5=0，所有 M5–M9 仍 opt-in，x64-only 冻结（ARM64 QEMU/RV64/selfhost seed/Stage B–C 扩展不推进）；无默认推广/性能/speedup/C4/统一 IR/VM/完整 LuaJIT 3.0/hook-aware XI mcode/selfhost ASan/strict-zero-UB 声明；当前计数 70 scripts/xi 24/quick 68/default 140/ASan 71 文件×2=142（历史 M9 68/22/66/136/69×2=138，历史 W2 M9 候选单独 67/21/65/134/68×2=136，历史 M8 合并树 66/20/64/132/67×2=134）。权威分离指标、冻结项与 stale-doc 审计见 `coord/x64/g4_convergence_ledger.md`，当前计数/证据见 `v3/docs/V3_STATUS.md` 顶部与 `v3/docs/X64_CONVERGENCE_SPEC.md` 顶部状态块。
>
> 三项 **prior audit estimates**（方向对齐约 75–85%、直接核心工作占比约 10–18%、#1092 核心完成度约 5–10%）记录在 `coord/x64/GOALS.md` 与 `coord/x64/g4_convergence_ledger.md`，不是本文件给出的百分比，也不是本轮/当前新测量；三项必须分开看。

本文记录对历史基线 `v3-integ` 集成树（基线提交 `9990ca23`）的路线审查：
哪些工作与 Mike Pall 的 LuaJIT 3.0 / #1092 方向一致，哪些仍是可审查的
垂直切片而非核心统一 IR 引擎，当前证据能支持什么结论、缺陷/缺口在哪里，
以及后续工作的优先顺序和参考论文/一手资料。

本文只做审查记录，不修改代码、proof、verifier、测试计数或既有验证结论；
所有验证数字与提交身份仍以对应 proof 文档和提交历史为准。

## 1. 核心判断（Thesis）

- **方向总体对齐 #1092**：使用官方 C + DynASM + Lua 代码库，默认行为与
  可选开关保持兼容，沿 SSA 统一 IR、可执行解释器、现有 trace JIT 重用与
  减少 fallback 的方向推进。
- **但在审计基线 `9990ca23`，M0–M4 只是可审查的垂直切片（reviewable vertical slice），还不是
  核心统一 IR 引擎**：XI-SSA 以 per-function sidecar 形式存在，覆盖封闭子集；
  它没有取代原字节码解释器、原字节码 recorder 或手写 `*.dasc`。
- **最大架构风险是长期并存的 side-by-side IR/VM**：XI 的 `LXIR` 解释器/窄
  JIT 消费器与官方 bytecode/trace IR 两条语义/验证管线并存。如果 M0–M4
  继续只增加封闭模板而不定义收敛路径，很容易固化为一套永久并行原型，
  而不是 #1092 所需的统一引擎。
- **需要明确的收敛判据（convergence criteria）**：什么条件下由同一套 IR
  同时驱动解释执行、trace/JIT、guard/deopt；什么条件下旧 bytecode 解释器、
  原 recorder 路径和手写 `*.dasc` 被替换或退出维护；以及未能收敛时的
  诚实定位（实验原型而非 VM 替换）。在这些判据和性能/回退证据补齐前，
  不应把当前树称为完整 LuaJIT 3.0 或统一 IR JIT。

## 2. 与 #1092 方向对齐的部分

- **官方代码库与默认兼容**：实现遵循官方 C99 + DynASM + Lua 目录/风格，
  没有使用 Rust（早期 Rust 尝试已归档）；新增能力为 opt-in、显式原型或
  独立模块，默认不改 LuaJIT 2.1 语义，不伪造官方版本号。
- **SSA lowering / verifier / interpreter over real `TValue`**：
  `src/lj_xi*` 实现字节码 → CFG/支配树/PHI → packed SSA `LXIR`、独立
  verifier 与无字节码 C 解释器；M1 起直接在真实 Lua 栈 `TValue` 槽上执行，
  包含字符串常量、局部表、原始表读写、写屏障/GC 生根、入口与运行时
  guard、安全回退。这证明了“可执行统一 IR + 语义可验证”的工程可行性。
- **XIB1 provenance / preload**：`xi.dump` / `xi.preload` 提供显式 canonical
  `XIB1` 二进制（LE、CRC-32、64-bit 原型指纹、模板表规范化），严格校验后
  经 `lj_xi_verify` 和 re-lowering provenance 才附着 sidecar；它没有改变
  `string.dump` 输出，也不是自动持久化，但为 IR 身份/来源审查提供了
  可复现边界。
- **M3/M4 复用标准 trace/JIT 管线**：M3 的 v4 def→slot/natural-loop 元数据
  与 M4 的只读表加载都在官方 trace 状态机内由 `src/lj_xi_jit.c` 消费，
  复用标准 optimizer（`lj_opt_*`）、snapshots/deopt（`lj_snap.c`）、
  assembler（`lj_asm.c`）、mcode 生成与 `BC_LOOP`→`BC_JLOOP` patch，而
  不是另写后端或 mcode emitter。
- **可审查的验证纪律**：独立 verifier、差分 harness、trace/source/docs
  audit、固定提交与 SHA-256 身份、明确区分候选与集成树、显式列出不支持
  语义和“非性能/非零 warmup/非完整 3.0”声明，整体上比只给口号式声明
  更可复核。

## 3. 尚未构成 #1092 核心的部分

- **M0–M4 仍是 sidecar 封闭子集（审计基线 `9990ca23` 时）**：M0–M2 覆盖标量/真值/局部表/只读
  upvalue/固定调用/多返回白名单，M3 只接受封闭 numeric-loop，M4 只增加
  closed read-only table loads（无 stores/allocations/calls/globals/
  upvalue 写/metamethod trace ops/动态 key/table PHI/body branches/嵌套循环/
  side traces）。这些路径与原 bytecode 解释器、原 recorder 并存，未成为
  主执行引擎的默认路径。（post-M9 当前树仍为 opt-in sidecar + 受限 trace 桥；M5–M9 只增加 closed slices，未改变此架构判断。）
- **M3/M4 JIT 映射到既有 trace IR，而不是新的统一 SSA JIT**：XI IR 只是
  生成现有 trace IR 的受限前端；反过来官方 recorder/trace optimizer 并不
  消费通用 `LXIR`，也没有用同一 IR 完成解释执行、录制、优化和 deopt。
  因此目前是“两个 IR 世界 + 一个受限桥接”，不是 #1092 设想的核心统一
  IR 引擎。
- **Selfhost Seed M0a–M0c 不是字节码 VM/自举固定点/`dasc` 淘汰**：M0a/M0b
  是构建期由宿主 LuaJIT + `v3/selfhost` 生成/驱动的小型独立 kernel ELF
  （自有堆、mark-sweep GC、显式 roots、字符串/表/函数/闭包/调用帧），
  M0c 增加可选 `LJ3VM` 外部 loader。它们仍依赖构建期宿主 LuaJIT
  generator/verifier/oracle，guest IR 子集窄，x86-64 Linux only，
  stop-the-world GC 无增量/写屏障/弱表/finalizer，不是官方字节码执行器，
  没有宿主独立 bootstrap 固定点，也没有淘汰 `*.dasc`。
- **Stage B 的实验性必须保持清晰标签**：Stage B 删除 obsolete
  x86/arm/ppc/mips/mips64 VM/DynASM/emitter/disassembler 后端时，新的
  baseline 后端（x64-v3、ARM64 Crypto、RV64 RVA23）尚未实现（manifest 中
  `implemented=0`），当前只保留 x64 GC64 与 provisional arm64；后续
  `v3/qemu-arm64-runtime` 分支已对现有 provisional arm64 后端完成远程 Docker
  QEMU user-mode 运行期验证（见 `ARM64_QEMU_VALIDATION.md`），但这不是新的
  ARM64 Crypto baseline 后端，也不改变 RV64 未验证/未实现。这是先删除旧后端、
  尚无替代实现的实验性政策分支，**非 #1092 共识，也不是上游已采纳的删除
  声明**；文档和后续分支必须继续明确标注，不能把政策拒绝或文件删除包装成
  上游决定。
- **缺少性能与 fallback 证据（审计基线时的缺口；后由 C1/G2b/G2c 部分补充）**：Mike Pall 对 SSA 解释器的公开权衡是
  “SSA 解释器会稍慢一些，但 JIT 会聪明得多、更少依赖解释器回退”。
  审计基线时只有 M0 早期探测（约比 `-joff` 慢 3.7x、比 trace JIT 慢 28x 的报告），
  M3/M4 明确不做性能声明；还没有覆盖标准程序与真实工作负载的系统基准，
  无法量化“解释器变慢多少、JIT fallback/deopt 减少多少、整体是否值得”。
  **Post-audit update**：C1 9-workload 证据/排名、C2 受限验证与 G2b/G2c 低负载共享主机指示性 timing 已归档（`coord/x64/bench.md`、`X64_BENCH_BASELINE.md`、`V3_STATUS.md`）；仍无 quiet-host 预注册 C4 对比，本文件不虚构新测量或 speedup 结论。

## 4. 可审查性现状（Reviewability status）

**已具备的工程可审查性**：

- 入口与状态：`v3/README.md`、`v3/docs/V3_STATUS.md`、`V3_DESIGN.md` 记录
  分支、特性矩阵、限制与历史 provenance。
- XI-SSA 证据链：`XI_SSA_M0.md` / `XI_SSA_PROOF.md`、`XI_SSA_M1.md` /
  `XI_SSA_M1_PROOF.md`、`XI_SSA_M2.md` / `XI_SSA_M2_PROOF.md`、
  `XI_SSA_PRELOAD.md` / `XI_SSA_PRELOAD_PROOF.md`、`XI_SSA_M3.md` /
  `XI_SSA_M3_PROOF.md`、`XI_SSA_M4.md` / `XI_SSA_M4_PROOF.md`、
  `XI_SSA_M5.md` / `XI_SSA_M5_PROOF.md`、`XI_SSA_M6.md` / `XI_SSA_M6_PROOF.md`、
  `XI_SSA_M7.md` / `XI_SSA_M7_PROOF.md`、`XI_SSA_M8.md` / `XI_SSA_M8_PROOF.md`、
  `XI_SSA_M9.md` / `XI_SSA_M9_PROOF.md`，配套
  `test/v3/xi_ssa_*.lua`、`v3/verify_m3/`–`v3/verify_m9/`、
  `coord/x64/m9_verify_track.md`/`lead_logs/m9_*`。
- 平台政策与工具链：`PLATFORM_B_PROOF.md`、`platform_baseline.tsv`、
  `v3/scripts/`（`test/v3/run.sh`、`gate.sh`、`asan.sh`、`matrix.sh`、
  `crossbuild.sh`、`doc_check.sh`）以及固定 committed SHA/epoch 记录；ARM64
  QEMU 运行期验证与修复记录见 `ARM64_QEMU_VALIDATION.md`。
- 候选与集成树分离：proof 文档保存候选 commit 的 PASS/FAIL 历史与集成树
  复验身份，审阅者可按固定提交与脚本复核，而不是只信摘要数字。

**仍存在的审查缺口**：

- **原始日志在仓库外**：大量构建/验证原始日志位于
  `/workspace/luajit3/coord/`（例如 `xi_m4_verify_logs/`、
  `platform_b_verify_logs/`），未随仓库提交；proof 只保留摘要和路径引用，
  外部审阅者无法仅从 git 历史重放全部日志。
- **没有形式化证明**：当前靠 CFG/SSA verifier、差分测试、trace audit、
  source/docs audit 和人工 invariants，不是 Coq/Isabelle 等机器检查的
  语义 soundness proof，也没有对所有 IR pass 的端到端翻译验证。
- **运行期验证仍以 x64 为主，但 provisional ARM64 已有 QEMU 首轮证据（历史/冻结记录）**：
  现有 proof 的 clean build、运行时测试和 trace 验证都在远程 x64 Linux 上
  完成；后续 `v3/qemu-arm64-runtime`（基于 `9990ca23`）已完成保留的 provisional arm64 后端的
  Docker/QEMU user-mode 历史验证（clean 跨构建 0 warnings/errors、`test/v3/run.sh`
  58×2=116 RC=0、M0–M4/preload 差分全 PASS、同树 x64 回归 116/116，见
  `ARM64_QEMU_VALIDATION.md`）。但尚未有物理 ARM64 硬件验证、ARM64 ASan/UBSan、
  每提交自动化 ARM64/RV64 CI 运行矩阵；`arm64-crypto` 新 baseline 后端仍未实现，
  RV64 仍未验证；历史 proof 保留其当时 x64 范围。x64-first 期间该分支冻结，仅作历史 provisional arm64 证据，非当前 x64 核心能力。
- **UBSan 口径偏宽**：ASan/UBSan 任务允许既有 recover-mode UBSan 诊断行，
  仅统计 `lj_xi*` 零告警；严格的 zero-UB（`V3_ASAN_STRICT_UB` 独立任务）
  尚未作为常规门禁验证，因此不能宣称全局无 UB。（后续 C2 已提供 restricted M0–M5 fuzz、strict `lj_xi*` UBSan 与 checkhook 证据，见 `C2_VERIFICATION.md`；仍非全局零 UB。）
- **历史与当前措辞混用**：同一文档里同时存在 M3 历史基线、M4 当前消费者、
  Stage A/C 历史政策、候选 FAIL 与集成 PASS 等记录；虽已做 provenance
  标注，仍容易被断章取义，需要持续清理/区分“当前能力”与“历史快照”。
- **缺少随机化全 Lua 差分 fuzz 与性能套件**：现有差分主要覆盖 curated
  子集/封闭模板；没有针对完整 Lua 语义的随机程序差分 fuzz，也没有可复现
  的性能/fallback/deopt/编译时间/内存/mcode 大小对比套件。（后续已补 C2
  restricted M0–M5 子集 fuzz/strict-UB/checkhook 与 C1 9-workload 基准；
  完整 Lua 随机差分 fuzz、quiet-host 性能套件与 C4 阈值证据仍未完成。）

## 5. 参考论文与一手资料

以下仅列有把握的标题/年份/venue；不确定的 venue 不补造。相关性是审查
视角，不代表当前实现已经采用或验证了论文中的全部技术。

| 文献/资料 | 与本项目的关系 |
|---|---|
| Cytron et al., “Efficiently Computing Static Single Assignment Form and the Control Dependence Graph”, ACM Transactions on Programming Languages and Systems (TOPLAS), 1991 | SSA 构造、支配树/dominance frontier 与 PHI 放置的理论基础；对应 XI lowering/verifier 的 CFG-SSA 设计。 |
| Braun et al., “Simple and Efficient Construction of Static Single Assignment Form”, Compiler Construction (CC), 2013 | 实用的按需/增量 SSA 构造方法；可作为 lowerer 简化与 verifier 交叉校验的参考，但不应假定当前实现逐行等同该算法。 |
| Bala et al., “Dynamo: A Transparent Dynamic Optimization System”, PLDI 2000 | 早期透明动态优化/代码缓存与运行时优化系统；对理解 trace/动态编译与运行时身份管理有背景价值。 |
| Gal et al., “Trace-based Just-in-Time Type Specialization for Dynamic Languages”, PLDI 2009 | trace JIT 的类型特化、guard 与 trace 录制模型；是理解官方 LuaJIT recorder/snapshot/deopt 管线及 M3/M4 复用方式的核心背景。 |
| Bolz et al., “Tracing the Meta-Level: PyPy’s Tracing JIT Compiler”, ICOOOLPS 2009 | 解释器与 trace JIT 协作/meta-tracing 的另一条路线；对照“解释器与编译器共享语义/IR”的收敛目标。 |
| Würthinger et al., “One VM to Rule Them All”, Onward! 2013 | 统一 IR/多语言运行时的架构参照；用于审视“单一 IR 驱动解释、编译与优化”的长期设计，而不是把当前 sidecar 当作等价实现。 |
| Chevalier-Boisvert & Feeley, “Lazy Basic Block Versioning”, 2015 | 以基本块版本化/惰性类型特化减少类型分析依赖的替代思路；作为类型特化与 fallback 策略比较参考（此处不标注未确认的会议/期刊）。 |
| Hölzle, Chambers, Ungar, “Debugging Optimized Code with Dynamic Deoptimization”, PLDI 1992 | 动态 deoptimization 的经典来源；对应 guard exit/snapshot 恢复与未来完整 deopt 语义的设计约束。 |
| Wang et al., “Jitk: A Trustworthy In-Kernel Interpreter Infrastructure”, OSDI 2014 | 面向内核/安全场景的可信 JIT/解释器验证实践；对照当前项目“有 verifier/audit 但无形式化证明”的缺口。 |
| Lopes et al., “Alive2: Bounded Translation Validation for LLVM”, PLDI 2021 | 有界翻译验证（translation validation）的工程范例；可作为未来校验 XI/trace IR 变换与源码/字节码语义一致性的方向，但当前项目未实现此类验证。 |
| Leroy, “Formal Verification of a Realistic Compiler”, Communications of the ACM (CACM), 2009 | CompCert 编译器形式化验证的经典工作；作为“收敛判据 + 可信编译链”的高标准参照，而非当前测试审计的等价替代。 |
| LuaJIT issue #1092（LuaJIT/LuaJIT#1092）与 Mike Pall 公开说明 | #1092 是 LuaJIT 3.0/统一 IR/JIT 路线的一手需求来源；Mike Pall 在邮件列表/issue 中对 SSA 解释器“稍慢但 JIT 更聪明、减少 fallback”的权衡说明是本审查核心论点的直接依据（本仓库 `V3_DESIGN.md` §1 有摘录）。 |
| LuaJIT 源码：`src/lj_ir.h`、`src/lj_record.c`、`src/lj_snap.c`、`src/lj_opt_*.c`、`src/lj_asm.c` | 官方 trace IR 定义、录制器、snapshot/deopt、优化 pass 与 assembler 的一手实现；M3/M4 目前映射到这套既有 trace IR，理解它也是判断“统一 SSA JIT 尚未完成”的依据。 |

## 6. 优先下一步（Prioritized next steps；历史审计快照，非当前待办）

> 以下条目保留审计基线时的原建议；post-M9 处置见本节末尾 addendum 与顶部状态指针。

1. **先写架构收敛规格（architecture convergence spec）**
   明确一套 IR 管线如何同时服务解释执行、trace/JIT 与 deopt；定义 XI `LXIR`
   与官方 trace IR 的关系（替换、下沉为同一 IR，还是保留桥接但给出退出条件），
   定义判断收敛的里程碑与 **`dasc` 淘汰/旧 bytecode 解释器退出**的判据。
   在该规格下决定每个 M 阶段是向主引擎收敛还是冻结为实验分支，避免永久
   side-by-side。x64 收敛规格见 [`X64_CONVERGENCE_SPEC.md`](X64_CONVERGENCE_SPEC.md)。
2. **补齐性能/fallback 基准**
   用标准程序与真实工作负载比较官方 LuaJIT 2.1、当前 M4、`-joff`（以及
   XI 解释器路径），记录 JIT hit/fallback/deopt、compile time、内存占用、
   mcode/code size；同时量化 Mike Pall 所说的“解释器稍慢 vs JIT 更少回退”
   净收益。没有这组证据，不应作性能或“更接近 3.0”的强声明。
3. **把语义 generalization 指向主引擎，而不只扩展封闭模板**
   从 closed numeric-loop / closed read-only table-load 的白名单模板逐步扩展到
   通用 CFG lowering 与更完整 Lua 语义（表/字符串/调用/upvalue/元方法/异常/
   vararg/coroutine 等），并让 XI 路径成为主引擎或主引擎的正式前端，而不是
   只增加永远无法覆盖主程序的封闭模板。
4. **验证加固**
   增加随机化 Lua 子集差分 fuzz（含 bytecode/default/`-joff`/XI 交叉）；
   对 IR verifier 做属性/变异测试与拒绝矩阵；补 snapshot/deopt 翻译测试；
   单独设置 strict zero-UB（`V3_ASAN_STRICT_UB`）任务；把关键日志/摘要/哈希
   以可提交工件或可重建脚本纳入仓库；继续推进 ARM64 QEMU 运行期矩阵自动化
   （已有 provisional arm64 首轮全量验证记录，仍需物理硬件/ARM64 sanitizer/
   RV64 与每提交 CI 矩阵）。
5. **给 Stage B 独立实验标签，selfhost 只服务核心 VM/`dasc` 目标**
   Stage B 后端的政策删除保持独立实验分支/清晰标签，不当作上游共识或
   替代实现已经就绪；只有在新 baseline 后端、迁移与兼容策略存在时才推进
   删除。Selfhost 工作只在能服务核心 VM/官方字节码执行/`dasc` 替换时继续
   扩展；否则应明确它是独立原型，避免与核心统一 IR 路线争抢范围。

### 6.1 Post-M9 status addendum (outside the original audit)

- 架构规格已写出并按设计保留：`X64_CONVERGENCE_SPEC.md`（C0–C5 契约/冻结规则）；原 §6 的 M5 提案已实现为前置切片并在规格中标记 resolved/historical，不再是 next step。
- C1 9-workload 证据/排名、C2 restricted fuzz/strict `lj_xi*` UBSan/checkhook、G2b/G2c/G2d/G2e 低负载共享主机指示性 timing 已存在；仍无 quiet-host 预注册 C4 对比、无新百分比或 speedup 声明。
- M5 为前置 branch/PHI 切片（非实测收益证明）；M6 降低 #1 isolated table-store shape；M7 降低 #3 isolated coercion shape；M8 仅降低 #2 isolated effect-free pure-helper shape；M9 仅降低 #4 isolated bounded body-local fresh `TNEW` fixed-array shape（W2 冻结候选 `bddb91d5` + W3 PASS `d1ffb97d`，lead merge `a2b7c0db`，lead remote integration validation PASS；G2e M9 timing `b0252858`/`d849ce53` merge `8a00ebcd` 确认 accepted 与 exact regressions，W1 self-run evidence，W3 verification N/A）。剩余 blocker：#2 通用 call-frame/whole-call fallback-deopt、#4 通用 alloc/GC-escape、#5 string CAT/LEN；统一 IR/VM/JIT 替换、`dasc` 淘汰、完整 LuaJIT 3.0 均未完成，C4/C5=0，无 default promotion。
- 验证仍是受限子集/审计/差分/随机构造测试，无形式化 soundness proof；原始日志仍多在仓库外 `coord/`；ARM64 QEMU 仅为基于 `9990ca23` 的 provisional arm64 历史记录（非物理硬件、无 ARM64 ASan/UBSan、非新 baseline 后端），RV64 未实现/未验证；Stage B/C 与 selfhost seed 冻结为独立原型，非 #1092 共识。
- 当前权威状态/证据以顶部指针、`V3_STATUS.md` 顶部、`XI_SSA_M9_PROOF.md`（SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962`）、`coord/x64/m9_verify_track.md`、`coord/x64/m9_verify_logs/`、`coord/x64/lead_logs/m9_*`、`XI_SSA_M8_PROOF.md`、`X64_BENCH_BASELINE.md`、`coord/x64/g4_convergence_ledger.md`、`v3/bench/results/x64_m9_*`、`coord/x64/bench_logs/m9_*` 为准；G2d W1 M8 final benchmark 已完成并合并（`58c4d6a1`，merge `9c0b8763`；W1 self-run evidence，lead 审阅，W3 不适用于 bench/docs-only follow-up），G2e post-M9 W1 timing/artifacts 已完成并合并（`b0252858`/`d849ce53`，merge `8a00ebcd`；W1 self-run evidence，lead 审阅，W3 不适用于 bench/docs-only follow-up；indicative only，no speedup/C4/default/full-3.0 claim），本文件不重新测量或扩大其无 speedup/C4 声明。
