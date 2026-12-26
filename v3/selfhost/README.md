# LuaJIT 3.0 自托管 SSA VM / 编译器原型（`v3/selfhost/`）

> 实验原型，**不是生产 VM**，不修改官方 C 源码，也不声称是已发布的 LuaJIT 3.0。
> 纯 Lua 5.1 兼容代码，位于官方 LuaJIT 仓库（基线 `b82d612`）的独立目录中，
> 用来验证 #1092（LuaJIT 3.0）中 **Self-hosted VM / VM Bootstrap / `*.dasc` 淘汰** 方向的可行
> 垂直切片，并量化 Mike Pall 所说的“**基于 SSA 的解释器会稍慢一些**”在本原型中的来源。

## 1. 对应 #1092 / Mike Pall 的 v3.0 设计约束

| #1092 / v3 主题 | 本原型的落点 |
|---|---|
| VM 和 builtins 用 Lua 写 | `compiler.lua`（前端+解析器+SSA 编译器）、`vm.lua`（SSA IR 解释器）、`lib.lua`（Lua 实现的 base/string/table/math 子集）、`ir.lua`（校验器/文本 dump）。 |
| 淘汰手写 `*.dasc` 逐架构汇编 | 本原型不导出任何 DynASM/dasc 后端；VM 以可执行 SSA IR 为唯一中间表示，文本 dump 与 verifier 都在 Lua 层。 |
| VM Bootstrap / 先有鸡问题 | `bootstrap.lua` 提供 stage 0/1/2/3：宿主官方 LuaJIT 只需负责加载源码与最小 primitives；stage1 由自托管 VM 执行 `compiler.lua` 产出的 IR 来构建编译器自身 `C1`；stage2 做 `C1p == C2p` 编译器 IR 固定点；stage3 把 `lib.lua`+`vm.lua` 本身编译成 IR 在 VM 上跑出嵌套 VM2。 |
| 解释器/编译器语义一致性 | `compiler.lua` 自带完整词法/语法解析器，只此一个前端；`ir.lua` verifier 对所有生成/自举 IR 做结构、PHI 前驱、SSA 支配关系/使用顺序校验；`tests/` 与宿主官方 LuaJIT（默认与 `-joff`）逐字节差分比对。 |
| 基于 SSA 的解释器“稍慢” | `vm.lua` 用 SSA 值槽 + 基本块调度 + 块入口 PHI 并行复制；`bench.lua` 与 `vm.stats` 动态统计指令数、块进入次数、PHI 执行槽位、调用帧数，量化慢的来源（见第 6 节）。 |
| 更聪明、少回退的 JIT | 本原型是解释器，不实现 JIT；但 SSA IR 的 `PHI/值/元组/侧效应` 结构为后续接统一 IR（XI-SSA）/JIT 预留了边界。 |
| 字符串 Pattern 重写等其它 #1092 项 | 只做了 Lua 侧 pattern 子集用作语义测试，不涉及官方 `lib_string.c` 重写（由独立 pattern 子任务负责）。 |

## 2. 文件与架构

```
v3/selfhost/
  opcodes.lua     数值 opcode 表（SSA 指令 + 终结符）
  compiler.lua    词法/语法解析 -> AST -> 词法作用域解析（闭包/upvalue）-> SSA IR
  ir.lua          IR verifier（CFG/PHI/支配关系/定义唯一性/操作数范围）+ 确定性文本 dump
  vm.lua          SSA IR 解释器（显式调用栈、SSA 值数组、PHI 并行复制、元表/闭包/错误）
  lib.lua         Lua 实现的标准库子集（基础/字符串+pattern/表/数学）
  bootstrap.lua   宿主纯 Lua 驱动：stage0/1/2/3 与 IR dump/verify
  tests/          10 个差分测试语料（112 行输出）
  run_tests.sh    串行差分测试（宿主 default/-joff vs stage0..3，均有 timeout）
  bench.lua       串行基准驱动（宿主 JIT/-joff vs SSA JIT/-joff + 统计）
v3/docs/selfhost-ssa-report.md   中文设计/实现/实测报告
```

### 2.1 SSA IR 结构

`compiler.lua` 生成 `proto` 表（输入/输出都是普通 Lua 表）：

- **常量区**：`proto.consts[1..nconst]`，值 id `1..nconst` 在所有块中隐式定义；`nil` 常量也占位（用 `nconst` 显式计数，不依赖 `#`）。
- **SSA 值 id**：`nconst+1..nvalues`，每个值只由**一条**指令或一个参数/PHI 定义；每个函数有独立的 id 空间。
- **基本块**：`proto.blocks[i] = { id, phis, instrs, term }`，终结符为 `JMP`、`BR`、`RETURN`；`BR` 按真值（仅 `nil/false` 为假）分支。
- **PHI / 并行复制**：块入口 `phis = { {dst, args={{pred=blockid,val=id},...}}, ... }`；解释器进入块时先按前驱块 id 找出所有 PHI 的入参，读入可重用的临时数组 `frame.tmp`，再统一写回所有 PHI 目标——这是**并行复制**语义，循环交换 `a,b = b,a` 产生的 PHI 循环依赖不会被顺序覆盖。
- **循环携带 PHI**：`while`/`repeat`/数值 `for`/泛型 `for` 头部为当前活跃外层局部变量和隐式控制变量建立 PHI；`break`/条件出口在汇合块生成 PHI。
- **变量与闭包**：未被捕获的局部变量直接映射到 SSA 值（赋值即换 env 中的 SSA 值）；被嵌套闭包捕获的局部变量使用堆单元 `CELLNEW/CELLGET/CELLSET`，闭包通过 `CLOSURE` 捕获单元（每轮循环的循环变量/局部变量重新 `CELLNEW` 保证每迭代独立捕获）。全局变量用 `GETGLOBAL/SETGLOBAL`，upvalue 用 `GETUPVAL/SETUPVAL`。
- **多返回值/vararg**：运行时用带 `n` 字段的元组表表示多结果；`CALLM/VARARGM` 产生元组，`TUPLEGET` 提取，`CALL1/VARARG1` 取第一个；调用参数/返回/表构造的最后一项通过 `multi`/`SETLISTM` 展开，赋值按目标数调整。
- **算术/比较/逻辑/表/元表**：`ADD..GE`、`UNM/NOT/LEN`、`GETTABLE/SETTABLE/NEWTABLE/SETLISTM`、`CELL*`、`TONUM/FORCMP`、`CALL0/CALL1/CALLM`、`CLOSURE`。
- **错误/pcall**：`error`/`pcall`/`xpcall` 在 `lib.lua` 实现，`pcall` 用宿主 `pcall` 包裹 `vm:call`，因此 VM 内部抛出的错误（含元方法/运行时错误）可被 guest 捕获；错误字符串不附带源码行定位（见限制）。

### 2.2 解释器要点（`vm.lua`）

- 每个 guest 调用帧一个 `vals` 数组，按静态 SSA 值 id 索引；常量在帧入口从 `proto.consts` 拷到 `vals[1..nconst]`（这是实测的一处“槽位开销”）。
- guest→guest 调用走显式帧栈，不递归宿主 Lua 栈；`pcall` 重入 `run_closure` 时用宿主栈。
- guest 表是普通宿主/外层表；guest 元表放在旁路 map（`vm.metatables`），避免嵌套自举时与外层 VM 的元表冲突。
- guest 闭包用一个占位宿主函数对象作为身份句柄，真实 `proto/upvals` 放在旁路 `vm.closures`；`type(fn)=="function"` 与函数相等语义自然成立。
- 元方法实现：`__index`/`__newindex`（表或函数链）、`__add/sub/mul/div/mod/pow/unm/concat`、`__eq`（双方同一个 `__eq` 函数才调用，匹配 LuaJIT 5.1 行为）、`__lt`、`__le`（无 `__le` 时回退 `not (b < a)`）、`__call` 链、`__tostring`。
- `vm.stats` 可选计数：`instr/blocks/phi_blocks/phi_exec/calls/vm_calls/host_calls/frames/returns`（默认 `nil`，不污染基准；`bench.lua --stats` 打开）。

## 3. 支持的 Lua 子集（能力）

- 词法/语法：十进制/十六进制数字、短字符串转义、长字符串/长注释、行注释、标识符、5.1 全部中缀/一元运算符（无位运算/`//`/`goto`/`::label::`）。
- 语句：`local`、`local function`、`function a.b:c(...)`、多重赋值/多目标、`if/elseif/else`、`while`、`repeat ... until`、数值 `for`（正/负 step）、泛型 `for`（`in explist`，支持 `ipairs/pairs/next/string.gmatch` 迭代器）、`break`、`return`（含最后一项多返回值展开）、`do` 块、方法调用 `obj:m()`、函数调用语法糖 `f"str"`/`f{...}`。
- 表达式：`nil/true/false/数字/字符串`、表构造（数组/键/[expr]/最后位置项多返回展开）、索引、算术（含字符串数值 coercion）、比较、`and/or` 短路（CFG + PHI 实现结果值）、`..`、`#`、`not`、一元 `-`、`...`、闭包。
- 闭包/upvalue：递归局部函数、共享 upvalue、多层传递捕获、循环每迭代捕获、shadow。
- 多返回值/vararg：赋值调整、表构造展开、函数参数展开、`return` 展开、括号截断为单值、`select`、`{...}`。
- 元表：`setmetatable/getmetatable/rawget/rawset/rawequal`、`__index`/`__newindex`/算术/连接/比较/`__call`/`__tostring`/`__metatable` 保护。
- 错误：`pcall`/`xpcall`/`error`/`assert`、错误对象（字符串/表）、元方法/运行时错误捕获。
- 库：`print/type/tostring/tonumber/ipairs/pairs/next/select/unpack/assert/error/pcall/xpcall/collectgarbage`；`string` 的 `byte/char/sub/len/rep/upper/lower/reverse/find/match/gmatch/gsub/format`（pattern 子集）；`table` 的 `concat/insert/remove/sort/maxn`；`math` 的 `floor/ceil/abs/sqrt/sin/cos/tan/asin/acos/atan/atan2/exp/log/log10/pow/fmod/modf/frexp/ldexp/min/max/random/randomseed/huge/pi`。

### 明确的未支持项/原型缺口

- 无 `goto/labels`、5.2+ 语法、位运算、`//`；无 coroutine/`yield`；无 `require`/`package`/`io`/`os`/`debug`/`ffi` 的 guest 版；无完整 GC/弱表语义（`__mode` 仅作为元表字段保存，嵌套 VM 的弱表退化为强引用）。
- 元表的 `__len`（表）、`__gc`、`__pairs`、`__ipairs`、`__metatable` 细节、userdata、指针等未实现或与 LuaJIT 5.1 不完全一致（表 `#` 用原始长度；`__le` 回退已实现）。
- 错误信息不模拟 `chunk:line:` 前缀和完整调用栈；`error(msg, level)` 的 level 被忽略以保持对象/消息稳定（测试用 `error(msg,0)` 对比）。
- pattern 子集不含 `%b`、`%f`、`%1..%9` 回溯引用、`\0` 等边界细节；`string.format` 只支持 `%%/%s/%d/%i/%u/%o/%x/%X/%c/%f/%q` 基本 flags/width/precision，`%e/%g` 为 tostring 近似。
- 数值 `for` 的 step 为 0、极端浮点边界与 LuaJIT 行为未完全对齐（`FORCMP` 对 step=0 直接不进入循环）。
- 未做尾调用优化；表构造函数/模式匹配为教学级实现，非性能/防 ReDoS 优化版本。
- `error()`/栈回溯、GC 压力测试、host `dofile` 动态加载不在 guest 支持范围。

## 4. Bootstrap 流程与“仍有宿主承担什么”

`bootstrap.lua` 用法（宿主官方 `src/luajit`，默认与 `-joff` 均可）：

```sh
cd <repo>
./v3/selfhost/run_tests.sh                 # 差分测试 stage0..3 × default/-joff
./src/luajit v3/selfhost/bench.lua         # 串行基准（宿主 JIT/-joff vs SSA JIT/-joff）
./src/luajit v3/selfhost/bootstrap.lua --stage 0 --run v3/selfhost/tests/02_fib_recursion.lua
./src/luajit v3/selfhost/bootstrap.lua --stage 1 v3/selfhost/tests/*.lua
./src/luajit v3/selfhost/bootstrap.lua --stage 2 --run v3/selfhost/tests/03_loops_phi.lua
./src/luajit v3/selfhost/bootstrap.lua --stage 3 v3/selfhost/tests/*.lua
./src/luajit v3/selfhost/bootstrap.lua --dump v3/selfhost/tests/03_loops_phi.lua
```

| stage | 谁编译 guest | 谁执行 IR | 验证点 |
|---|---|---|---|
| 0 | 宿主 Lua 运行 `compiler.lua`（原生） | 宿主 Lua 运行 `vm.lua` 解释器 | 最快；验证前端/SSA IR/VM/内置库语义 |
| 1 | 宿主先编译 `compiler.lua` -> `C0`；**VM 执行 `C0` 得到编译器模块 `C1`**；`C1`（VM 内运行）编译 guest；`opcodes.lua` 也在 VM 上执行得到 guest 操作码表 | VM | 编译器自身跑在自托管 VM/IR 上；10 测试输出与宿主一致 |
| 2 | `C1` 在 VM 内编译 `compiler.lua` -> `C1p`；VM 执行 `C1p` 得到 `C2`；`C2` 再编译 `compiler.lua` -> `C2p`；**`dump(C1p) == dump(C2p)` 固定点**；`C2` 编译 guest | VM（`C2` 在 VM 内） | 编译器自举固定点（本机 dump 253,443 字节一致）；全部测试通过 |
| 3 | 宿主编译 `lib.lua`、`vm.lua` 为 IR；**VM 执行它们构造出 `VM2`**；guest IR 在 `VM2` 上执行 | 外层 `VM0` 解释 `VM2` 解释器 IR，再解释 guest IR | VM 实现本身作为 guest IR 在 VM 上运行的 VM-in-VM 验证；10 测试全部通过 |

**仍由宿主承担的部分（诚实说明）**：

- 宿主进程仍是官方 `luajit` 可执行文件；`bootstrap.lua` 用宿主 `loadfile`/`io.open` 读取 `.lua` 源文件并驱动 stage；尚未产出不依赖宿主的 standalone ELF/嵌入 runner（即 #1092 最终要解决的 bootstrap 鸡生蛋最后一公里）。
- `lib.lua` 在加载时从外层运行时捕获一组**最小 primitives**（列于 `lib.lua` 头部：`type/tostring/tonumber/error/select/unpack/pcall/print/next/rawget/rawset/rawequal/collectgarbage`、`string.byte/char/sub/len/rep`、`math.*` 初等函数/常量）。在 stage1 中这些来自外层 VM 自己的 `lib.lua` 内置库；在 stage0 来自宿主官方 LuaJIT；**没有**使用 `ffi` 或宿主私有 API。
- 词法/解析器、SSA 构建/优化、IR verifier/dump、VM 解释执行、builtins 除上述 primitives 外均为本目录 Lua 代码。stage3 中 bootstrap 驱动者仍由宿主运行；`VM0` 解释器代码本身仍是宿主 LuaJIT 执行。

## 5. 测试与验证

`run_tests.sh` 串行执行（所有子进程带 `timeout`）：

- 宿主官方 `luajit` 默认 JIT 与 `-joff` 直接运行 `tests/*.lua`，两者输出必须一致（当前 112 行输出）。
- stage 0/1/2/3 × {默认, `-joff`} 各自运行同一批测试，输出必须与宿主逐字节一致；stage2 额外断言 stderr 含 `fixed point ok`；stage3 断言 `nested VM2 built`。
- 当前本机结果：**全部通过**（10 测试、112 行输出，stage0≈0.03–0.12s，stage1≈0.95–1.15s，stage2≈6.2/8.8s，stage3≈1.2–1.3s，含进程内编译/验证开销）。

测试语料覆盖：递归 fib/factorial/互递归/深递归；循环/PHI/数值 for/break/嵌套/交换并行复制/短路；闭包/共享 upvalue/多层传递/循环捕获/shadow；多返回值/vararg/展开/截断/表构造；表构造/长度/pairs/ipairs/next/元表/rawget/保护元表；错误/pcall/xpcall/错误对象；字符串/模式子集/format；方法/多赋值/全局/排序/数学；循环 pcall/闭包混合压力。

## 6. 基准实测与“SSA 稍慢”来源分析

`bench.lua` 串行启动 4 个模式 × 3 个基准的独立进程（`host_jit`=官方 LuaJIT 默认、`host_off`=官方 `-joff` 寄存器字节码解释器基线、`ssa_jit`/`ssa_off`=本 SSA 原型；`reps` 预热后在计时区重复，报告 `total/reps` 单工作单元）。本机一轮结果（2026-12-26，`/workspace/luajit3/integ/src/luajit`，`timeout 180`；不同运行有约 ±5–15% 波动）：

| 基准（单工作单元） | host_jit | host_off (`-joff`) | ssa_jit | ssa_off (`-joff`) | ssa_jit/host_jit | ssa_jit/host_off | ssa_off/host_off |
|---|---:|---:|---:|---:|---:|---:|---:|
| fib(22) | 0.00046s | 0.00146s | 0.1468s | 0.2076s | 310× | 99× | 140× |
| numloop n=100000 | 0.00051s | 0.00178s | 0.0585s | 0.2090s | 116× | 33× | 117× |
| tableloop n=20000 | 0.00029s | 0.00075s | 0.0266s | 0.0826s | 92× | 36× | 110× |

动态计数（`vm.stats`，单工作单元；`instr` 为 IR 指令，PHI/终结符另计）：

| 基准 | instr | blocks | phi_exec | phi_blocks | calls / frames | static phis |
|---|---:|---:|---:|---:|---:|---:|
| fib(22) | 257,919 | 143,285 | 9 | 2 | 57,313 / 57,314 | 9 |
| numloop(100k) | 500,013 | 300,004 | 700,012 | 200,003 | 0 / 1 | 19 |
| tableloop(20k) | 180,618 | 80,005 | 280,018 | 60,004 | 0 / 1 | 32 |

**解读（哪些是 SSA 本身的“稍慢”，哪些是纯 Lua 原型成本）**：

1. **PHI/并行复制是循环型负载中最大的 SSA 专属额外开销**：`numloop` 每个内层迭代动态约 5 条指令 + **7 个 PHI 槽**（`700,012/100,000`）+ 3 次块进入；PHI 占动态微操作（指令+PHI）的约 **58%**（7/(5+7)），块调度再占 ~20%。`tableloop` 两个数组循环合计每轮约 14 个 PHI 槽。PHI 在解释器中要做：按前驱块 id 扫描 `args`、读旧值写入 `tmp`、并行写回目标槽；循环头/if 汇合每次都执行。且本原型采用保守的“为所有活跃外层变量建 PHI”策略，`n/reps/v` 等循环内不变的变量也生成冗余 PHI（verifier 有效但浪费）；后续若做 pruned SSA/live phi placement、PHI 槽合并，这项开销可显著下降。
2. **块调度与 SSA 值槽**：纯 SSA 使每个临时值占独立静态槽（`vals` 数组的读写/索引），基本块入口要分发 PHI 与块终结符；`numloop` 每迭代 3 次块进入、`tableloop` 4 次/对循环；与寄存器字节码的隐式 `pc` 单循环调度相比多出块边界成本。
3. **调用/帧初始化型负载（fib）PHI 可忽略**（只有 9 次根循环 PHI）：主要成本是 57,314 次帧创建、按参数/常量（每帧拷贝 `nconst` 到 `vals`）初始化、57,313 次调用分发与 143,285 次块解析；动态 ~4.5 条指令/调用。这里慢主要来自**纯 Lua 解释器原型的每指令/每帧常数开销**，不是 SSA PHI。
4. **相对官方 LuaJIT 的绝对倍率**（33–310×）不代表成熟实现中 SSA 对寄存器字节码的倍率：官方 `-joff` 是高度优化的 C 寄存器字节码解释器（且 `host_jit` 还开了 trace JIT）；我们的 `vm.lua` 是单文件纯 Lua `if/elseif` 解释器。与 Mike Pall“SSA 解释器会稍慢一些”一致的方向是：SSA 带来 PHI/并行复制、块调度与额外中间槽位，这些在本原型中被放大；但 SSA IR 让 JIT 侧可直接基于支配关系/PHI 做优化、减少 trace JIT 的 NYI 断崖回退，是 v3 的核心权衡。
5. 本原型无寄存器 lowering / 寄存器字节码 VM 对照实现；官方 LuaJIT `-joff` 作为寄存器字节码基线已纳入上表（`host_off`）。若后续加 `lower_phis` 为每边并行复制 + 寄存器槽合并，可在同一原型内进一步拆分“寄存器 vs SSA”差异。

## 7. 下一步（接入官方/统一 IR/JIT 的路线）

1. **接入官方构建/统一 IR**：将本目录作为 `v3/selfhost` 实验入口；下一步把 `proto/PHI/值` 映射到官方 XI-SSA 统一 IR（#1092 Unified IR），共享 dominance/escape/类型信息；为 JIT 记录器提供 SSA 块/PHI 边界，减少解释器回退依赖。
2. **builtins 迁移顺序**：先 base（`type/tostring/tonumber/pcall/error/assert/raw*`）→ `table`/`math` → `string`（含防 ReDoS/低分配 pattern，结合 pattern 子任务）→ `io/os` → `ffi` 兼容层；每批先跑 differential fuzzing（随机生成 Lua 5.1 子集程序对比官方 LuaJIT/-joff 输出、错误对象、元表边界）。
3. **bootstrap 收尾**：消除宿主 `loadfile/io` 依赖：IR 序列化成字节流并内置最小启动器（可先用 C 写最小读 IR/初始化 primitives 的 loader，长期自托管）；把 stage2 固定点从编译器扩展到 `lib.lua`/`vm.lua`/`ir.lua` 全模块；做 standalone `luajit3-selfhost` 最小可执行。
4. **SSA/解释器性能**：pruned/live PHI 布局（只对循环内被赋值或影响后代的变量建 PHI）、trivial PHI 消除、PHI 并行复制循环分解与槽合并（coalescing）、常量表不每帧拷贝（只读常量区/缓存帧模板）、按 opcode 分派表/线程化解释器、多返回值元组分配优化；再实现寄存器 lowering 做同原型 A/B 量化。
5. **语义补齐**：错误位置/栈回溯、coroutines、完整 GC/弱表、`__len` 等 5.2/5.1 扩展边界、pattern 完整语义与对抗测试、独立 IR verifier 的 dominance/type 更严格检查与 JIT 回退计数。

## 8. 限制与整合注意

- 只新增 `v3/selfhost/` 与 `v3/docs/selfhost-ssa-report.md`，**未改官方 C 源码**；运行不依赖 `ffi`/宿主私有 API；不需要网络/CNB。
- 两个 VM 嵌套时弱表/GC 不真实回收，长时间运行可能内存增长；原型测试规模小可接受。
- 所有测试/基准都需在 `<worktree>` 中串行运行并带 `timeout`；基准数据是原型参考值，不是官方性能回归门限。
