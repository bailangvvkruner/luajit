# LuaJIT 3.0 自托管 SSA VM / 编译器原型（`v3/selfhost/`）

> 实验原型，**不是生产 VM**，不修改官方 C 源码，也不声称是已发布的 LuaJIT 3.0。
> 纯 Lua 5.1 兼容代码，位于官方 LuaJIT 仓库的独立目录中，用来验证 #1092（LuaJIT 3.0）
> 中 **Self-hosted VM / VM Bootstrap / 统一 SSA IR / IR codec / `*.dasc` 淘汰** 方向的
> 可运行垂直切片，并量化 Mike Pall 所说的“**基于 SSA 的解释器会稍慢一些**”在本原型中的来源。
> 本分支的固定点、确定性 dump/codec 与文档均以当前工作树实测为准；文档不硬编码固定点
> dump 字节数（由 `bootstrap.lua` 运行时打印 bytes/hash）。

## 1. 对应 #1092 / 设计约束

| #1092 / v3 主题 | 本原型的落点 |
|---|---|
| VM 和 builtins 用 Lua 写 | `compiler.lua`（前端+解析器+SSA 编译器）、`vm.lua`（SSA IR 解释器）、`lib.lua`（Lua 实现的 base/string/table/math 子集）、`ir.lua`（校验器/确定性文本 dump）、`ir_codec.lua`（版本化二进制 IR codec v1）。 |
| 淘汰手写 `*.dasc` 逐架构汇编 | 本原型不导出任何 DynASM/dasc 后端；VM 以可执行 SSA IR 为唯一中间表示，文本 dump/二进制 codec/verifier 都在 Lua 层。 |
| VM Bootstrap / 先有鸡问题 | `bootstrap.lua` 提供 stage 0/1/2/3（见第 5 节）：stage1 由自托管 VM 执行 `compiler.lua` 产出的 C0 构建 C1；stage2 做 `C0==C1p==C2p` 编译器固定点与 **opcodes/ir/lib/vm/compiler 全模块 C0/C1/C2 固定点**；stage3 用 guest **C2** 编译 `lib.lua`/`vm.lua`/guest 测试，构造嵌套 VM2 并在 VM2 上运行测试。 |
| 解释器/编译器语义一致性 | `compiler.lua` 单个前端；`ir.lua` verifier 对所有生成/自举 IR 校验结构、PHI/支配/使用顺序、proto/debug 字段、行号、资源上限以及 opcode `O` 数值 **和 `names`** 与规范表一致；`tests/` 与宿主官方 LuaJIT（默认与 `-joff`）逐字节差分比对。 |
| 确定性 IR / 可序列化 | `ir.lua` dump 包含每条指令/终结符的 `@line`（缺失与 0 均稳定编码），常量/名字/字符串使用自定义确定性编码（IEEE-754 位、NaN/inf/-0、二进制字符串转义，不依赖宿主 `%q`/`tostring`）；`ir_codec.lua` 提供 magic/version/schema/opcode 绑定/hash 的二进制 v1。 |
| 基于 SSA 的“稍慢” | `vm.lua` 用 SSA 值槽 + 基本块调度 + 块入口 PHI 并行复制；`bench.lua`/`vm.stats` 可统计动态指令数、块进入、PHI 槽、调用帧（见第 7 节）。 |
| 更聪明、少回退的 JIT | 本原型是解释器，不实现 JIT；SSA IR 为后续统一 IR（XI-SSA）/JIT 预留边界。 |
| 字符串 Pattern/Format 等 | selfhost 侧有纯 Lua pattern 引擎（含 `%b/%f/%1..%9`、有界 work/depth）和 `string.format` 网关（原生 formatter primitive）；官方 `src/lib_string.c` 重写由独立分支/文档负责。 |

## 2. 文件与架构

```
v3/selfhost/
  opcodes.lua     数值 opcode 表（O + names，49 个 opcode）
  compiler.lua    词法/语法解析 -> AST -> 作用域/upvalue -> SSA IR（含语句行号）
  ir.lua          IR verifier（CFG/PHI/支配/操作数/行号/字段/opcode names/限制）
                  确定性文本 dump（@line、确定性数字/字符串编码）+ 32-bit hash
  ir_codec.lua    版本化确定性二进制 IR codec v1（serialize/deserialize/verify）
  vm.lua          SSA IR 解释器（显式帧栈、SSA 槽、PHI 并行复制、元表/闭包/错误）
  lib.lua         Lua 实现的标准库子集（基础/字符串+有界 pattern/表/数学）
  bootstrap.lua   宿主纯 Lua 驱动：stage0..3、全模块固定点、codec smoke、
                  --selfcheck、--fixedpoint-selftest
  tests/          19 个测试文件：16 个 guest 差分语料（01..13,16_v3_syntax,
                  18_phi_semantics、19_stack_tco）+ 3 个 host-only 测试（14 verifier、
                  15 compiler negative、17_ir_codec）
  run_tests.sh    严格串行差分测试（宿主 default/-joff vs stage0..3；均有 timeout）
  bench.lua       串行基准驱动（宿主 JIT/-joff vs SSA；见第 7 节说明）
v3/docs/selfhost-ssa-report.md   中文设计/实现/实测报告
```

### 2.1 SSA IR 结构

`compiler.lua` 生成 `proto` 表（输入/输出都是普通 Lua 表）：

- **常量区**：`proto.consts[1..nconst]`，值 id `1..nconst` 在所有块中隐式定义；`nil` 常量也占位（`nconst` 显式计数，不依赖 `#`）。
- **SSA 值 id**：`nconst+1..nvalues`，每个值只由一条指令/参数/PHI 定义，每函数独立。
- **基本块**：`proto.blocks[i] = { id, phis, instrs, term }`；终结符 `JMP/BR/RETURN`；`BR` 仅 `nil/false` 为假。
- **PHI / 并行复制 / 清理**：块入口 `phis = { {dst, args={{pred,val},...}}, ... }`；解释器进入块时先读旧值到临时数组再统一写回（交换循环正确）。`compiler.lua` 在 finalize 后做确定性 PHI 清理：转发所有非 self 入参相同的 trivial PHI、删除无用户 PHI，并按升序紧致重映射值 id（常量仍占 `1..nconst`，IR schema 不变）。
- **行号/调试元数据**：指令有可选 `ins.line`，终结符有可选 `term.line`（语句级行号；缺失表示 0）；dump 始终输出 `@<line>` 且缺失/0 归一为 `@0`；verifier 校验非负整数/范围。行号是部分调试信息（无变量名/完整 traceback）。
- **变量与闭包**：非捕获局部变量映射到 SSA 值；捕获变量用堆单元 `CELLNEW/CELLGET/CELLSET`；`CLOSURE` 捕获父 cell/upvalue；每轮循环重新建单元保证独立捕获。
- **多返回值/vararg/命名 vararg**：元组表 `{n=..., [1..]}`；`CALLM/VARARGM/VARGT` 产元组，`TUPLEGET` 提取，`CALL1/VARARG1` 取首值；参数/返回/表构造末项展开。
- **控制流/操作**：`ADD..GE`、`UNM/NOT/LEN/BNOT/IDIV/BAND/BOR/BXOR/SHL/SHR/SAR`、`GETTABLE/SETTABLE/NEWTABLE/SETLISTM`、`CELL*`、`TONUM/FORCMP`、`CALL0/CALL1/CALLM`、`CLOSURE`。
- **错误/pcall**：`pcall/xpcall/error/assert` 在 `lib.lua`；VM 运行时错误尽量带 `chunk:line:` 前缀（有语句行号时），内部库错误不泄漏宿主路径；无变量名/完整栈回溯，`error(msg, level>=2)` 只是降级处理。

### 2.2 确定性 dump、verifier 与 IR codec v1

- **`ir.dump(proto, O)`**：输出 proto name/chunk（转义字符串）、nparams/vararg/nconst/nvalues/nupvals、常量表、参数、每块 PHI/指令/终结符（每条指令/终结符带 `@line`）、递归子 proto。数字常量用 `nan`/`inf`/`-inf`/`0`/`-0`/`0xhhhh...`（IEEE-754 位）确定编码；字符串用 `"..."` 转义 `\"`、`\\`、非可打印字节 `\xNN`；避免宿主 `%q`/`tostring` 差异。
- **`ir.verify(proto, O)`**：校验 proto/debug 字段（`name`/`chunkname` 为 string、`nparams`/`nupvals`/`is_vararg`/params 长度）、常量类型/字符串长度、行号（非负整数/上限，含不可达块）、块/PHI/指令/终结符操作数布局与支配关系、资源上限（深度/块/值/常量/指令/PHI/参数总数）、cycle/shared child，以及 `O` 数值映射与 `names` 与规范 `OPCODE_NAMES` 一致（`O[name]==index`，names 数组完全匹配；不接受缺失/额外/乱序名字）。`ir.same_opmap(a,b)` 同时比较 O 和 names。
- **`ir_codec.lua` v1**：纯 Lua 5.1，`serialize(proto, O) -> bytes`，`deserialize(bytes, O) -> proto | nil, err`。格式：magic `LJ3IR\0` + version u32=1 + schema u32=1 + opcode 表（id+name）+ opcode hash + 递归 proto payload + 末尾总 hash（覆盖 header+payload）。完整字段：name/chunkname/nparams/is_vararg/nupvals/nconst/nvalues、常量（nil/bool/number IEEE-754 bit 含 -0/inf/NaN 规范化为 0x7ff8000000000000/string NUL/高位字节）、params、blocks/phis/instrs/term、所有变长操作数（call args、CLOSURE srcs、multi、TUPLEGET index、TONUM kind、SETLISTM start 等）、`ins.line`/`term.line`（保留缺失/存在）、child protos。反序列化先校验输入大小、magic/总 hash、version/schema 和 opcode 表绑定+hash；随后每个字段在按 count/length 分配或循环前检查剩余字节与该字段/累计预算/深度/字符串上限（超限/畸形输入在触发字段处立即拒绝，不按恶意声明值预分配），拒绝截断、尾部多余、坏 tag、未知/不匹配 opcode、超限/count bomb、坏 flag/line/closure kind；成功后再用传入 `O` 调用 `ir.verify(proto,O)`。序列化确定性（同 proto 多次/多模式字节一致）。`deserialize` 失败返回 `nil, "IR codec: ..."` / `IR verify ...`，不抛异常/不 OOM。

### 2.3 解释器要点（`vm.lua`）

- 每 guest 调用帧一个 `vals` 表，按静态 SSA id 索引；常量 id `1..nconst` 不拷入帧，而是通过每 proto 共享的 `__index = proto.consts` 元表直接解析到不可变 `proto.consts`（verifier 保证所有写 dst 都 `> nconst`）；显式帧栈（`max_frames=10000`），guest→guest 调用不递归宿主 Lua 栈。
- PHI 执行快路径：VM 内弱键旁路缓存按 proto 惰性预计算每块每个前驱的 `pred -> phi args 源/目标 id` 计划（不序列化、不改 dump/固定点），块入口直接按前驱查表并行复制，避免逐 PHI 线性扫描 `phi.args`。
- guest 表是普通宿主/外层表；guest 元表放旁路 map，避免嵌套自举冲突；闭包占位宿主函数 + 旁路 `closures` 记录 proto/upvalues。
- 元方法：`__index/__newindex`、算术/位运算/`//`/`..`/一元、`__eq`（双方 same handler）、`__lt`/`__le`（双方 same handler；无 `__le` 时回退 `not (b<a)` 且同一 `__lt` handler；否则报 `attempt to compare` 不泄漏宿主路径）、`__call` 链（上限 64）、`__tostring`。
- 可选 `vm.stats`（`instr/blocks/phi_blocks/phi_exec/calls/vm_calls/host_calls/frames/returns`），默认 `nil`。
- 错误：`pcall` 重入宿主栈（bootstrap floor）；运行时错误按当前 `chunk:line` 格式化；帧上限报 `stack overflow`；无 guest TCO（深尾递归仍撞帧上限）。

## 3. 支持的 Lua / v3 子集与库能力

- **词法/语法**：十进制/十六进制整数、短字符串转义（十进制 `\ddd` 等）、长字符串/长注释、行注释、标识符；已包含 v3 语法切片（`16_v3_syntax.lua`）：`//`/`//=`、位运算 `& | ~ << >> ~>>`（含一元 `~`）、复合赋值（`+= -= *= /= //= %= &= |= ~= <<= >>= ~>>= ..=`）、命名 vararg `...name`（const 表 1..n + `.n`）、短 lambda `|params| -> expr`。仍未支持其他 v3 方言（`const`、`continue`、`goto/::label::`、可选链 `?.`、`?:` 三元、十六进制浮点 `0x1p2`、数字下划线、`\x`/`\z` 转义完整细节等）；按子集明确报错。
- **语句/表达式**：`local`、`local function`、`function a.b:c(...)`、多重赋值、`if/elseif/else`、`while`、`repeat...until`、数值/泛型 `for`（正/负 step、step=0/-0/NaN 行为已对拍）、`break`、`return`、`do`、方法调用、`f"str"`/`f{...}`；表构造/索引/算术/比较/短路 `and/or`/`..`/`#`/`not`/一元 `-`/`...`/闭包；错误/多返回/vararg/元表子集。
- **错误位置**：语句级行号写入 IR；运行时/`error` level 1 字符串/部分库错误带 `chunk:line:`；库内部 chunk 被过滤；没有局部变量名、字段名、完整 traceback、`error(msg, level>=2)` 调用栈解析；`xpcall` 扩展参数不完整。
- **string**：`byte/char/sub/len/rep/upper/lower/reverse`、`find/match/gmatch/gsub`（pattern 支持 class、集合/范围/取反、capture 含位置 capture、`%0..%9`/`%1..%9` 回溯引用、`%b`、`%f`、量词 `* + - ?`、`^$`、函数/表替换、`gsub maxn`；work/depth 上界 `PAT_WORK_LIMIT=60000`、`PAT_DEPTH_LIMIT=180`，有界但可能比宿主更早报 `pattern too complex`，无 memo，纯 Lua 递归回溯）、`format`（见下）。
- **`string.format`**：先由 Lua 校验 flags/width/precision 和指令集 `%d/%i/%u/%o/%x/%X/%c/%s/%q/%e/%E/%f/%g/%G/%%`；实际转换委托给捕获的宿主 `string.format` primitive（保留 `%q`、`%e/%g`、NaN/Inf/-0、64-bit 整数回绕等精确行为）；不支持的 `%a/%p` 等明确报 guest 错误；`%s` 直接交宿主 formatter，不调用 guest `__tostring`；错误剥掉宿主路径后加 guest 位置。
- **table/math/base**：`concat/insert/remove/sort/maxn`（remove 越界不破坏表、maxn 忽略非数字、sort 检测非法比较器并报错而非宿主栈溢出）；`math` primitives + `min/max/random/randomseed`；`pairs/ipairs/next/rawget/rawset/rawequal/unpack/setmetatable/getmetatable`（`__metatable` 保护）/`select/collectgarbage`。
- **明确的未支持项/原型缺口**：无 guest `coroutine/io/os/debug/ffi/bit/jit/utf8/buffer/package/load/loadfile/string.dump`；无完整 guest GC/弱表/`__gc` 隔离（`collectgarbage` 代理外层，嵌套 VM 元表/闭包旁路表在纯 Lua 嵌套下可能退化为强引用）；无 TCO/完整栈回溯/变量名 debug 表；pattern/format 仍非完整纯 Lua 实现（format 依赖 primitive）。

## 4. 解释器/编译器语义一致性细节

- 赋值求值顺序按 Lua 语义先固定 LHS 基址/索引/upvalue，再求 RHS；`a[i], i = f(), 3` 对拍。
- vararg 上下文在非 vararg 函数/方法/嵌套函数使用 `...` 报错带行号；顶层 chunk vararg 合法；命名 vararg 绑定 const 不可赋值/重声明。
- `for step=0/-0/NaN` 按宿主/`FORCMP` 对拍；比较元方法 same-handler 规则（`__eq/__lt/__le`）和错误信息对拍。
- `break`/`return` 后语句、非法 trailing statement 在 parser 拒绝；错误诊断不泄漏宿主 `compiler.lua` 路径。
- 行号：语句级 `stmt.line` 附加到生成指令/终结符；部分合成终结符可能缺失行号（dump 归一 0）；verifier 会拒绝负/非整/超限行号并检查 proto 字段类型。

## 5. Bootstrap 流程、全模块固定点与宿主 floor

`bootstrap.lua` 用法（宿主官方 `src/luajit`，默认与 `-joff` 均可）：

```sh
cd <repo>
./v3/selfhost/run_tests.sh                 # 差分测试 stage0..3 × default/-joff + 负例
./src/luajit v3/selfhost/bench.lua         # 串行基准（宿主 JIT/-joff vs SSA）
./src/luajit v3/selfhost/bootstrap.lua --stage 0 --run v3/selfhost/tests/02_fib_recursion.lua
./src/luajit v3/selfhost/bootstrap.lua --stage 1 v3/selfhost/tests/*.lua
./src/luajit v3/selfhost/bootstrap.lua --stage 2 --selfcheck --run v3/selfhost/tests/03_loops_phi.lua
./src/luajit v3/selfhost/bootstrap.lua --stage 3 --selfcheck --run v3/selfhost/tests/03_loops_phi.lua
./src/luajit v3/selfhost/bootstrap.lua --dump v3/selfhost/tests/03_loops_phi.lua
./src/luajit v3/selfhost/bootstrap.lua --fixedpoint-selftest --quiet
```

| stage | 谁编译 guest | 谁执行 IR | 保证/验证点 |
|---|---|---|---|
| 0 | 宿主 Lua 运行 `compiler.lua`（原生） | 宿主 Lua 运行 `vm.lua` 解释器 | 前端/IR/verifier/VM/lib 语义差分；无固定点保证 |
| 1 | 宿主编译 `compiler.lua` -> `C0`；VM 执行 C0 得 `C1`；C1 编译 `opcodes.lua` -> `OM1/O1`（host ir0 校验 proto，O 数值+names 对拍 host O0）；C1 编译 guest 测试 | VM（C1 在 VM 内） | 编译器自身跑在 VM/IR；O1 与 names 一致；14 guest 测试输出与宿主一致 |
| 2 | 同 stage1；C1 编译 `compiler.lua` -> `C1p`，VM 执行得 `C2`；C2 编译 `opcodes.lua` -> `OM2/O2`（O+names 对拍）；C2 编译 `compiler.lua` -> `C2p`；固定 C2 编译/验证/dump `opcodes/ir/lib/vm/compiler` 全模块（C0 host、C1、C2 三代；每个 proto 用 host ir0 对 host O0 和 guest O1/O2 maps 验证） | VM（C2 在 VM 内） | 编译器 `C0==C1p==C2p`；**5 模块三代 dump 字节+hash 完全一致**（含行号）；opcode O 数值且 names 一致；失败非零；动态打印 per-module bytes/hash（无硬编码字节数） |
| 3 | 同 stage2（C2 固定编译器）；**C2.compile**（非宿主 compiler0）编译 `lib.lua`/`vm.lua`/guest 测试；VM 执行 C2 编译的 lib/vm IR 构造 VM2，传入 guest 编译的 `OM2/O2`；C2 测试 IR 在 VM2 上执行；额外在 VM0 上运行 C2 编译的 `ir_codec.lua` roundtrip smoke（bound host ir0 verify） | VM0 解释 VM2 解释器 IR（C2 编译），再解释 C2 编译的 guest IR | 同 stage2 全模块固定点；stage3 log `compiler=C2+nestedVM`（无 compiler0 路径）；VM2 输出与宿主逐字节一致；codec guest smoke 成功 |

**`--selfcheck`**：默认 stage2；要求 stage>=2；校验 O O+names、`C0==C1p==C2p` 与全模块固定点，失败退出非零；stage3 下仍先做固定点再 VM2/测试。**`--fixedpoint-selftest`**：快速负向注入，故意改一个模块源码（opcodes `"ADD"`→`"AXD"`）和一代 proto 的一条 `ins.line`，验证同一固定点比较函数能拒绝 module mutation 与 line mutation。

**仍由宿主承担的 floor（诚实说明）**：

- 宿主进程仍是官方 `luajit` 可执行文件；`bootstrap.lua` 用宿主 `loadfile`/`io.open`/`os`/`arg` 读取源文件并驱动 stage；**本纯 Lua 原型尚无 standalone ELF / 最小 C seed loader / 独立 runner**（#1092 bootstrap 最后一公里）。
  - 注意：仓库另有 **seed M0a/M0b 独立垂直切片**（`v3/kernel/` + `v3/seed/`，见 `../docs/SELFHOST_SEED_M0.md`、`../docs/SELFHOST_SEED_M0B.md`）：M0a 为 guest-specialized CFG 生成 C（现归档 `seed/m0a_legacy/`，H-S1–H-S8 144 checks）；M0b 为当前默认的通用数据驱动 C VM 引擎 + 确定性 guest IR 数据，支持多函数/调用帧/多返回/闭包/upvalue/递归 cap 256（H-T1–H-T8 366 checks）。两者均为仅链接 libc 的 standalone ELF、自有 kernel GC/roots；但都不是本 selfhost 纯 Lua SSA VM 的官方字节码 loader/固定点 bootstrap，构建期仍依赖宿主 LuaJIT generator/verifier/oracle，未淘汰 `dasc`。
- `lib.lua` 加载时从外层运行时捕获最小 primitives（见 `lib.lua` 头部，含 `string.format` primitive）。stage1 来自外层 VM 的 lib；stage0 来自宿主官方 LuaJIT；无 `ffi`/私有 API。
- stage3 中 `VM0` 解释器代码本身仍作为宿主 Lua 运行；VM2 的 lib/make 与 vm/new 由 VM0 执行 C2 编译的 IR 构造，但 guest codec smoke 的 verify 绑定宿主 `ir0`（宿主 floor），不是完整独立自托管 chain。
- 全模块固定点保证的是 **C0/C1/C2 对同一源生成相同确定性 IR dump**，不是独立不依赖宿主编译器的 binary bootstrapping；host compiler 仍参与 C0 与校验。
- 无 guest TCO（深尾递归撞 `max_frames=10000`），无完整 guest GC/弱表/coroutine/io/os/debug/ffi，错误位置仅语句级（无变量名/traceback/error level>=2 完整支持）。
- 本轮未重跑完整基准 relmeasure；第 7 节基准数字是此前原型测量值，只作量级参考。

## 6. 测试与验证

`run_tests.sh` 严格串行（所有子进程带 `timeout`，当前默认 300s；外部调用再加 `timeout 600`/global flock）：

- 分类：**16 个 guest 差分测试**（`01..13`、`16_v3_syntax.lua`、`18_phi_semantics.lua`、`19_stack_tco.lua`）+ **3 个 host-only 测试**（`14_verifier_bad_ir.lua`、`15_compiler_negative.lua`、`17_ir_codec.lua`）；共 19 个测试文件。host-only 绝不被 guest 编译。
- 宿主官方 `luajit` 默认 JIT 与 `-joff` 直接跑 16 guest 测试，输出必须一致（当前 391 行）；host-only 测试也各在 default/-joff 下运行并比对输出。
- stage 0/1/2/3 × {default, `-joff`} 各跑同一批 16 guest 测试，输出与宿主逐字节一致；stage1/2/3 断言 `opcode map O1==O0 ok`；stage2/3 断言 per-module `fixedpoint X.lua ok` 与 `all-module fixed point ok`；stage2/3 `--selfcheck` 断言 `C0==C1p==C2p fixed point ok`；stage3 还断言 `nested VM2 built`、`C2-compiled lib.lua+vm.lua IR`、`guest C2/VM0 ir_codec smoke ok`、`compiler=C2+nestedVM` 且无 `compiler0`。
- 负例：stage0/1/2/3 编译错误（非 vararg `...`、trailing statement、no loop break）非零退出、无 stdout、诊断正确且不泄漏宿主 stack traceback/compiler 路径；bootstrap 参数/缺失文件/非法 stage/--selfcheck stage0 负例；`--fixedpoint-selftest` 的 module/line mutation 负例（default/-joff）；standalone `--selfcheck --quiet` 成功且无 stdout。
- `tests/17_ir_codec.lua` 覆盖：compiler/opcodes/ir/lib/vm 生成 proto 的 serialize/deserialize/dump/verify/re-serialize 字节一致；edge constants（nil/false/true/0/-0/inf/-inf/NaN/subnormal/1e308/NUL+高位字符串）；复杂 CFG/PHI/闭包/多返回/vararg/命名 vararg/短 lambda 往返并执行；truncation/bitflip/trailing/oversize/bad tag/坏 opcode/坏 flag/坏 closure kind/count bombs/version/schema/opcode entry+hash 不匹配/opcode map 绑定不匹配/语义验证失败拒绝；重复 serialize 相等。
- 本机完整 `run_tests.sh`（`LUAJIT=/workspace/luajit3/integ/src/luajit`，串行 flock，`TIMEOUT=300`）：P1-2+P1-1(TCO/reentry) 改动后全部通过，总耗时约 469s；各阶段实测（stage3 含 guest codec smoke）：stage0 0.787/0.938s，stage1 4.014/6.582s，stage2 31.104/50.095s，stage3 104.770/177.713s（均为 default/`-joff`）；具体耗时以运行时 stderr 的 `[selfhost] stage=... elapsed=` 为准。所有 stage 输出/诊断均无硬编码字节数；固定点 dump bytes/hash 每次计算并打印。全模块固定点仍为 C0==C1==C2（5 模块），compiler C0==C1p==C2p。
- `tests/14` 当前 64 个检查：含 line/proto/opcode names 负例、unreachable line、dump 缺失/0 行归一与指令/终结符行号灵敏度、`same_opmap` names 校验、TAILCALL 负例等。
- `tests/15` 覆盖 parser 负例（含 v3 语法错误）、合法形式执行与运行期 `chunk:line` 错误前缀对拍。
- `tests/16_v3_syntax.lua` 覆盖 `//`（含 -0/0/NaN/coercion/grid）、位运算（含 32-bit 环绕、shift mask、coercion/metamethod 错误）、复合赋值（plain/indexed/upvalue/global、求值顺序、元方法第三参 true、左右两侧元方法）、命名 vararg、短 lambda 等，与宿主对拍（guest+host）。
- `tests/18_phi_semantics.lua` 覆盖 dead/trivial PHI、不变/未读局部循环、并行赋值 2/3-cycle 与表交换、嵌套 if/loop 短路合并、break/重复循环、循环变量闭包捕获（数值/while/泛型 for）、多返回/vararg/table 展开与嵌套 return。
- `tests/19_stack_tco.lua` 覆盖 50k/100k 尾递归、互尾递归、尾调用多返回/vararg/方法/__call、括号截断非尾、非尾递归 stack overflow、错误行号定位、深层 pcall/__index/__call/算术/__tostring/sort/gsub 宿主重入预算与错误后恢复（default/-joff 与 stage0..3 输出一致，无内部 vm.lua/lib.lua 路径泄漏）。
- `tests/01..13` 覆盖递归/循环 PHI/交换并行复制/闭包捕获/多返回/vararg/泛型 for/表/元表/错误 pcall/字符串模式/方法/数学/压力/语义与 lib/pattern 差分。

## 7. 基准实测与“SSA 稍慢”来源分析（P1-2 实测）

`bench.lua` 串行启动 4 个模式 × 3 个基准的独立进程（`host_jit`=官方 LuaJIT 默认、`host_off`=官方 `-joff` 寄存器字节码基线、`ssa_jit`/`ssa_off`=本 SSA 原型；`reps` 预热后计时，报告 `total/reps` 单工作单元）。`luajit v3/selfhost/bench.lua --stats` 会打印动态/静态 PHI、`phi_exec`、frames 等计数，并断言四种模式结果值一致。以下为 P1-2 后实测（`/workspace/luajit3/integ/src/luajit`，串行 flock，`timeout 60`；不同运行有波动）：

| 基准（单工作单元） | host_jit | host_off (`-joff`) | ssa_jit | ssa_off (`-joff`) | ssa_jit/host_jit | ssa_jit/host_off | ssa_off/host_off |
|---|---:|---:|---:|---:|---:|---:|---:|
| fib(22) | 0.000443s | 0.001372s | 0.091955s | 0.227657s | 207.7× | 67.0× | 165.9× |
| numloop n=100000 | 0.000505s | 0.001772s | 0.048879s | 0.228899s | 96.8× | 27.6× | 129.1× |
| tableloop n=20000 | 0.000287s | 0.000741s | 0.017579s | 0.085173s | 61.2× | 23.7× | 115.0× |

动态计数（`vm.stats`，单工作单元；`instr` 为 IR 指令，PHI/终结符另计）：

| 基准 | instr | blocks | phi_exec | phi_blocks | calls / frames | static phis / values |
|---|---:|---:|---:|---:|---:|---:|
| fib(22) | 257,919 | 143,285 | 2 | 2 | 57,313 / 57,314 | 2 / 28 |
| numloop(100k) | 500,013 | 300,004 | 300,003 | 200,003 | 0 / 1 | 6 / 30 |
| tableloop(20k) | 180,618 | 80,005 | 80,003 | 60,003 | 0 / 1 | 7 / 39 |

P1-2 前基线对照：`phi_exec` fib 9→2（-77.8%），numloop 700,012→300,003（-57.1%，超过 review 50% 目标），tableloop 280,018→80,003（-71.4%）；静态 PHI fib 9→2、numloop 19→6、tableloop 32→7。fib 单帧路径（常量共享 + 去掉逐调用 `arg_at` 闭包）使 SSA 时间约 -36.8%/-10.4%（ssa_jit/ssa_off），numloop 约 -21.6%/-19.5%，tableloop 约 -30.8%/-22.4%，无 SSA 回退。绝对倍率主要来自纯 Lua 单文件解释器/块分发成本；后续槽合并、分派表/线程化解释器仍可继续降低。

## 8. 剩余差距 / 诚实边界

- **不是完整自构建/自托管**：全模块固定点仅证明 C0/C1/C2 生成的确定性 IR dump 相同（且 verifier 通过）；仍需 host `luajit`、`loadfile/io/os/arg`、lib primitives、VM0 以宿主 Lua 运行为 floor；本原型无 standalone C seed/ELF loader/`--from-ir` 独立产物启动。独立 seed M0a/M0b 仅覆盖各自窄 IR 子集（M0b 通用数据引擎可执行多函数/调用帧/多返回/闭包），与本原型 VM/固定点/IR loader 不同，也未替代 `dasc`。
- **TCO/host reentry 边界**：已实现 `TAILCALL` 帧复用（50k/100k 尾递归、互尾递归、多返回/vararg/方法/__call）与 VM 级 `host_depth`/`max_reentry=256` 预算（pcall/元方法/sort/gsub 回调可捕获 stack overflow 并恢复；内部 chunk 路径过滤已修正）；仍未做完整 traceback/变量名、host 栈最坏路径与嵌套 VM2 仍依赖宿主 Lua 栈/VM0 性能（stage3 单进程约 105/178s）。
- **错误保真仅为部分**：有语句级 `ins.line/term.line` 和 VM `chunk:line:` 前缀，但无局部变量/字段名、无完整 traceback、`error(msg, level>=2)`/xpcall 扩展参数/库 raise 全面定位未完成；部分合成终结符行号为 0。
- **builtins/GC/API 不完整**：缺 coroutine/io/os/debug/ffi/bit/jit/utf8/buffer/package/load/loadfile/string.dump/hot full table/math APIs；guest GC/弱表/`__gc`/OOM 隔离未实现，嵌套 VM 弱表旁路可能强引用；collectgarbage 代理宿主。
- **pattern/format 非完整纯 Lua**：pattern 是纯 Lua 有界回溯（60000 work/180 depth，无 memo，可能比宿主更早拒绝复杂合法模式；与 C 重写引擎不共享实现）；format 依赖宿主 formatter primitive（`%s` 不调用 guest `__tostring`，`%a/%p` 拒绝）；不是功能完整替代。
- **v3 方言仍为切片**：已有 `//`、位运算、复合赋值、命名 vararg、短 lambda；其余 v3 语法（const/continue/goto/可选链/`?:`/hexfloat/下划线/更多转义等）未实现；无完整 Lua 5.1 边界（如部分 long bracket/string escape、完整元方法/库边界）；error/pcall/xpcall 细节仍有差异。
- **IR codec 边界**：v1 pure Lua 固定 schema/opcode 表绑定，不支持跨 opcode 重编号迁移（按设计拒绝不匹配 opmap）、无压缩/流式外部引用；guest codec smoke 只在 VM0 上 roundtrip 小 proto 且 verify 绑定 host ir0，未做 VM2 内 codec/独立 loader；deserialize 拒绝畸形输入并返回 nil,err，但不是安全沙箱的完整 fuzz/ASan 覆盖。
- **性能/优化边界**：P1-2 已实现 trivial/dead PHI 清理、VM pred->args 计划缓存、帧常量共享和 bench 值一致性断言；尚未做非 PHI 指令死代码消除/块合并、槽合并、线程化解释器/JIT，且无性能 CI 阈值；bench 结果只代表本机串行测量。
- **其他 #1092 长期项**：统一 XI-SSA/C 引擎、JIT/CTFE/serializer-C 集成、完整 GC/FFI/coroutine/builtins、standalone seed、多平台验证等仍在大清单中；本原型不声称完成 #1092。
