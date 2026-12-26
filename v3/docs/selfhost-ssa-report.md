# #1092 Self-hosted VM / SSA 解释器原型报告

日期：2026-12-26  
分支 `v3/selfhost`（基线官方 LuaJIT commit `b82d612`；集成树 `/workspace/luajit3/integ`）  
范围：`v3/selfhost/` 新增纯 Lua 5.1 兼容原型；未修改官方 C 源码。  
定位：**可运行垂直切片/教学级原型**，不是生产 VM，不声称是已发布的 LuaJIT 3.0。

## 1. 目标与背景

#1092 的 v3.0 计划中，VM 和所有 builtins 用 Lua 写，以消除解释器/编译器语义不一致、淘汰逐架构 `*.dasc` 汇编，并解决 bootstrap 先有鸡问题。Mike Pall 指出：基于 SSA 的解释器会“稍慢一些”（赋值/临时变量需要 SSA 槽位，控制流和 PHI 调度开销更大），但 JIT 会更聪明、不再远依赖回退解释器，从而减少 LuaJIT 2 trace JIT 的 NYI 断崖式回退。

本原型交付：
1. Lua 编写的前端（词法/递归下降解析器）→ AST → 词法作用域/upvalue 解析 → **SSA IR**（基本块、SSA 值、PHI、并行复制、循环携带 PHI、多返回值/vararg 元组、闭包/捕获局部变量堆单元、表/元表、算术/比较/短路逻辑、if/while/repeat/数值 for/泛型 for、错误/pcall）。
2. 可执行 **SSA IR 解释器** + **IR verifier** + 确定性文本 dump。
3. Lua 实现的 builtins 子集（base / string+pattern / table / math），只捕获极小宿主 primitives。
4. `bootstrap.lua` stage0/1/2/3：编译器自举（stage2 编译器 IR 固定点）与 VM-in-VM 嵌套（stage3）。
5. 10 个差分测试（host default、host `-joff`、stage0..3 × default/`-joff` 输出逐字节一致）+ 串行基准与动态计数，量化 SSA 开销来源。

## 2. 前端与 SSA 编译设计

### 2.1 一个前端，避免语义分叉

`compiler.lua` 包含唯一的 lexer/parser（无外部前端依赖）：支持 Lua 5.1 常用子集（数字/字符串/长字符串/长注释、全部中缀/一元运算优先级、`and/or`、表的数组/键/`[expr]` 构造、函数/方法定义、局部函数、`if/elseif/else`、`while/repeat`、数值/泛型 `for`、`break/return`、`do`、vararg/多返回值、`function a.b:c`、调用语法糖）。

解析出的 AST 经过 resolver：
- 每个局部声明有唯一 `decl.id`；scope 栈处理 shadowing。
- 函数节点在定义位置解析名字；跨函数引用转为 upvalue 链描述符：`{source="local", decl=d}` 或 `{source="upval", idx=parent_uv_idx}`；被任何后代引用的局部声明标记 `captured=true`。
- 未解析名字为全局（`GETGLOBAL/SETGLOBAL`）。

### 2.2 变量与 SSA 构造

- **非捕获局部变量**：`fs.env[decl.id]` 保存当前 SSA 值 id；读变量零指令复用 SSA 值；赋值只更新 env 映射。因此非捕获局部变量本身不产生 MOVE/LOAD，且天然满足 SSA 单赋值定义。
- **捕获局部变量**：分配堆单元；声明时 `CELLNEW`，读 `CELLGET`，写 `CELLSET`；`CLOSURE` 捕获单元对象。函数参数若被捕获也在入口 `CELLNEW`。循环体每轮/循环变量每轮重新 `CELLNEW`，保证每迭代独立闭包捕获（测试 `loopcap`/`whilecap`/`captured-tbl` 验证）。
- **常量**：编译期用负号临时表示 `-const_index`，值用正号临时 id；函数 finalize 时统一重映射为 `1..nconst` 常量 + `nconst+1..nvalues` SSA 值。`nil` 常量占常量计数（`proto.nconst` 显式计数，不依赖 `#consts`，避免 Lua 数组 nil 洞）。
- **结构化控制流**：编译器以 `blocks` 表构建 CFG：
  - `if/elseif/else`：条件块 `BR` 到 then/else；每个分支结束时若未终止则 `JMP` 到 merge，并记录 `{block, env snapshot}`；merge 对每个活跃外层变量比较各前驱 env 值，全相同则复用值，否则插入 PHI（args 按前驱块 id 记录）。若所有分支都 `return`/`break`，merge 标为不可达并立即用 `RETURN` 终止（避免不可达前驱污染 PHI）。
  - `while`：头部块对活跃变量建 PHI（入口来自 pre，回边在循环体末尾补 args）；条件块 `BR` body/exit；`break` 收集边到 exit，exit 用 `merge_env` 建 PHI。
  - `repeat`：头部为 body 入口 PHI；body 作用域保留给 `until` 条件；条件 `BR exit/header`；回边与 break 进入 exit PHI。
  - 数值 `for`：`TONUM`（带 init/limit/step 错误语义）+ `FORCMP`（`(step>0 and i<=limit) or (step<0 and i>=limit)`）；隐式控制变量 PHI；循环变量是 body 局部绑定到控制值，若被捕获则每轮 `CELLNEW`；body 末尾 `ADD`+`FORCMP`+`BR header/exit`。支持正/负 step（step=0 未对齐，见限制）。
  - 泛型 `for`：`explist` 调整为 3 值（iterator, state, control）；头部 PHI；每轮 `CALLM iterator(state, ctl)`，`TUPLEGET[0]`，与 `nil` 比较分支 exit/body；循环变量绑定元组元素（可捕获）；回边 control = 第一返回值。
- **多返回值/vararg**：运行时元组 `{n=..., [1..]}`。`CALLM/VARARGM` 产生元组；单值上下文用 `CALL1/VARARG1`；赋值/`for in` 列表调整用 `eval_explist_adjust`（最后一项多返回时，若只需 1 值用单值指令，否则 `CALLM` + `TUPLEGET`；超出目标数的表达式仍编译丢弃求值）；表构造最后位置项用 `SETLISTM` 展开；`return` 终结符带 `vals` + 可选 `multi`；调用参数列表带可选 `multi`。
- **`and/or` 短路表达式**：不转布尔，直接 `BR` 控制求值，在 merge 用 PHI 合并“左值”或“右值”结果；保持 Lua 返回操作数本身而非布尔。
- **表构造/索引/元表**：`NEWTABLE`、`SETTABLE`/`GETTABLE` 走通用元表语义；`SETLISTM` 原始展开；`#` 用 `LEN`（字符串/表原始长度，原型未实现表 `__len`）。

### 2.3 指令集（`opcodes.lua`）

| 类别 | opcode | 语义 |
|---|---|---|
| 二元 | `ADD SUB MUL DIV MOD POW CONCAT EQ NE LT LE GT GE` | 数值/字符串/元方法语义；`GT/GE` 编译时交换为 `LT/LE` |
| 一元 | `UNM NOT LEN` | 取负/逻辑非/长度；`UNM` 支持 `__unm` |
| 数值 for | `TONUM(dst,a,kind)`、`FORCMP(dst,i,limit,step)` | 数值 coercion/错误消息；循环条件 |
| 多值 | `TUPLEGET(dst,t,idx)`、`VARARG1`、`VARARGM` | 元组取元素/vararg 单值/全量元组 |
| 单元 | `CELLNEW/CELLGET/CELLSET` | 捕获局部变量堆单元 |
| 全局/upval | `GETGLOBAL/SETGLOBAL/GETUPVAL/SETUPVAL` | 键为 SSA 值（通常常量字符串）；upval 索引立即数 |
| 表 | `GETTABLE/SETTABLE/NEWTABLE/SETLISTM` | 元表感知读写、构造、展开写入 |
| 调用 | `CALL0/CALL1/CALLM` | 0 结果/单值/多值元组；`args` 列表 + 可选 `multi` 元组展开 |
| 闭包 | `CLOSURE(dst,pidx,srcs)` | `src.kind=0` 捕获父局部 cell 值 id；`kind=1` 传递父 upval 索引 |
| 终结符 | `JMP(target)`、`BR(cond,t,f)`、`RETURN(vals,multi)` | 块尾跳转/分支（真值判定 nil,false 为假）/返回 |
| PHI | 块头 `phis={dst,args}` | 块入口并行复制；按前驱块 id 取入参 |

### 2.4 并行复制（PHI 语义）

块入口执行：
1. 对每个 PHI，按 `prev_block_id` 在 `args` 中找入参，读 `vals[arg.val]` 到可重用 `frame.tmp[i]`（**全部读旧值**）；
2. 再对所有 PHI `vals[phi.dst] = tmp[i]` 写回。
因此交换循环 `a, b = b, a`（测试 `phi-swap`：用 `a,b = b,a+b` 形成斐波那契式交换）在回边 PHI 之间即使存在循环引用/互换也能正确执行。验证测试 `03_loops_phi.lua` 输出与宿主一致。

## 3. IR verifier 与 dump（`ir.lua`）

`verify(proto, O)` 递归检查 proto 及子 proto：
- 块 id 连续、块有终结符、`JMP/BR` 目标合法、`BR` 两目标不同、返回值表合法；
- 从 entry(block1) 做可达性 DFS；计算 CFG 前驱；entry 无前驱；
- 迭代数据流计算支配集；
- 常量 `1..nconst` 视为处处定义；参数定义在 entry；每个指令/PHI 目标必须唯一且 `nconst < id <= nvalues`；
- 每个操作数必须是合法 value id；同块使用必须“先定义后使用”；跨块定义块必须支配使用块；PHI 入参值必须在其 `pred` 块末尾可用（定义块支配 pred 块或同块已定义），每个实际前驱恰好一个入参，禁止重复/未知前驱；
- 立即数/索引范围（`TUPLEGET idx>=0`、`GETUPVAL/SETUPVAL 1..nupvals`、`CLOSURE pidx`、`srcs` 长度与子 proto `nupvals` 一致、`SETLISTM start>=1`、`TONUM kind`）；
- 不可达块仍做结构终结符/目标检查，但不参与数据流使用检查（与编译器不可达 merge 处理配合）。

`dump(proto, O)` 输出确定性文本（常量表 repr、参数、每块 PHI/instr/terminator、递归子 proto），用于检查（`--dump`）和 stage2 固定点比较（`dump(C1p) == dump(C2p)`）。

## 4. SSA 解释器（`vm.lua`）

- **帧**：`{closure, proto, vals, varargs, block, prevblock, pc, tmp, ret_frame, ret_mode, ret_dst}`。`vals` 为按 SSA 值 id 的数组，帧入口预填常量前缀。`tmp` 复用给 PHI 并行复制。
- **显式帧栈**：guest→guest CALL 压入新帧，不递归宿主 Lua 栈；RETURN 把结果按调用模式（丢弃/首值/元组）写回调用者并恢复其 `pc`（已指向下一条指令）。宿主/builtin 函数直接调用并用 `pack` 保留多返回值；`pcall` 以宿主 `pcall` 包裹 `vm:call` 重入，可捕获 VM 内错误。
- **闭包身份**：`CLOSURE` 创建占位宿主函数 `function() end`，在 `vm.closures` 弱键旁路表记录 `{proto, upvals(cells)}`；因此 guest `type(fn)=="function"`、函数相等/作为表值/传给 pcall 都自然工作；guest 表是普通表，元表在 `vm.metatables` 旁路表，避免嵌套 VM 层元表冲突。
- **元表/值语义**：`__index`（原始查找后退元表表/函数链）、`__newindex`（raw 不存在才触发）、`__add` 等算术（数值/字符串 coercion 优先）、`__concat`、`__eq`（双方同一 `__eq` 才调用，符合 LuaJIT 5.1）、`__lt`、`__le`（缺失回退 `not (b<a)`）、`__call`（最多 64 层链）、`__tostring`。`ipairs/pairs/next/rawget/rawset/getmetatable/setmetatable` 在 `lib.lua` 实现，元表保护 `__metatable` 通过旁路 map 处理。
- **可观测统计**：`vm.stats` 可选（默认 nil）：`instr`（IR 指令执行数）、`blocks`（块入口数，含调用初始入口）、`phi_blocks`/`phi_exec`（执行到的带 PHI 块数/PHI 槽数）、`calls`/`vm_calls`/`host_calls`、`frames`（帧创建数）、`returns`；stats 打开只用于分析不计入基准计时。

## 5. Builtins（`lib.lua`）

- 顶层只捕获宿主 primitives：`type,tostring,tonumber,error,select,unpack,pcall,print,next,rawget,rawset,rawequal,collectgarbage`、`string.byte/char/sub/len/rep`、`math` 初等函数与 `huge/pi`。当 `lib.lua` 被编译后在外层 VM 上执行时，这些名字解析为外层 VM 自己 lib 提供的对应函数，实现逐层自举。
- Lua 实现的其余：`tostring`（支持 `__tostring`）、`tonumber`（2..36 base）、`error`（保持错误对象，不拼位置）、`assert`、`pcall/xpcall`、`pairs/ipairs/next`、`rawget/rawset/rawequal/unpack`、`setmetatable/getmetatable`（`__metatable` 保护）、`select`、`collectgarbage`、`print`。
- `string`：基本 `byte/char/sub/len/rep` 直接用 primitives；`upper/lower/reverse`、`format`（`%%/%s/%d/%i/%u/%o/%x/%X/%c/%f/%q`，宽度/精度/左对齐/零填充）、pattern 引擎（`find/match/gmatch/gsub`，支持 `.`、`%a/%c/%d/%l/%p/%s/%u/%w/%x/%z` 及大写补集、`%` 转义、`[...]` 集合/范围/取反、`* + - ?` 量词、`^ $` 锚、捕获 `(...)`、位置捕获 `()`、`%0/%1..%9/%%` 替换、函数/表 replacement；不含 `%b/%f/回溯引用`）。
- `table`：`concat/insert/remove/sort/maxn`；`sort` 为递归 quicksort，支持 guest 比较器（通过 `vm:call`）。
- `math`：暴露 primitives 及 Lua 实现的 `min/max`（可变参数校验）、确定性 LCG `random/randomseed`、`mod` 别名。

## 6. Bootstrap 链路实测

本机（`/workspace/luajit3/integ/src/luajit`，LuaJIT 2.1，2026-12-26）：

- 宿主编译 `compiler.lua`：约 0.14s（验证通过）。
- stage1：`C1` 在 VM 内加载约 0.00x s（模块顶层仅创建闭包表）；`C1` 在 VM 内编译 fib 测试 ~0.019s（早期版本）/ 整体 stage1 10 测试 ~0.95s(default)/1.15s(`-joff`)。
- stage2：`C1` 在 VM 内编译 `compiler.lua` ~2.2s(default)；C1p/C2p dump 固定点 253,443 字节一致；整体 stage2 ~6.2s(default)/8.8s(`-joff`)；且 C1 编译结果与宿主编译器 C0 的 dump 一致（编译器自举强校验）。
- stage3：宿主编译 `lib.lua`+`vm.lua`（0.15s）+ VM 执行构建 VM2（~0.24s default / 0.09s `-joff`）；VM2 上执行 10 测试总 stage3 ~1.2–1.3s，输出与宿主一致。
- `run_tests.sh` 全部通过（stage0..3 × {default,`-joff`}，全部 timeout 保护、串行）。

仍由宿主承担：宿主 `luajit` 进程与 `loadfile`/`io` 读源；`lib.lua` 捕获的最小 primitives；stage3 的 VM0 解释器自身运行在宿主 Lua 上。未使用 `ffi`/宿主私有 API。

## 7. 基准与 SSA 开销分解

详见 `v3/selfhost/bench.lua` 与 README 表。汇总（单工作单元 `total/reps`；一轮本机测量）：

| 基准 | host_jit | host_off(-joff) | ssa_jit | ssa_off(-joff) | ssa_jit/host_jit | ssa_jit/host_off |
|---|---:|---:|---:|---:|---:|---:|
| fib(22) | 0.00046s | 0.00146s | 0.1468s | 0.2076s | 310× | 99× |
| numloop 100k | 0.00051s | 0.00178s | 0.0585s | 0.2090s | 116× | 33× |
| tableloop 20k | 0.00029s | 0.00075s | 0.0266s | 0.0826s | 92× | 36× |

动态计数（单工作单元）：
- `fib(22)`：257,919 instr / 143,285 blocks / 9 phi_exec / 2 phi_blocks / 57,313 calls / 57,314 frames / 57,314 returns。PHI 可忽略；慢在帧创建、常量前缀拷贝、调用/块分发纯 Lua 解释器开销。
- `numloop(100k)`：500,013 instr / 300,004 blocks / **700,012 phi_exec** / 200,003 phi_blocks / 0 calls。每迭代 5 instr + 7 PHI 槽 + 3 块进入；PHI 占“指令+PHI”动态微操作约 58%，是 SSA 专属最大开销；且保守 all-active-vars PHI 产生冗余（`n/reps/v` 循环不变也建 PHI）。
- `tableloop(20k)`：180,618 instr / 80,005 blocks / 280,018 phi_exec / 60,004 phi_blocks / 0 calls；两个数组循环每对元素合计 ~14 PHI 槽；表读写元方法路径/值槽也加重。

结论：本纯 Lua 原型相对官方 LuaJIT 寄存器字节码(`-joff`) 33–140×、相对 JIT 92–439×；绝对倍率主要是原型解释器实现成本，不能外推为成熟 SSA VM 的最终倍率。但在本原型内部，SSA 带来的额外成本可按上述计数明确归因：循环 PHI 并行复制、块调度、静态值槽与帧常量初始化、冗余 PHI；其中通过 pruned/live PHI 与槽合并可显著消除。方向与 Mike Pall 的“SSA 解释器稍慢、JIT 更聪明”一致：解释器侧付出 PHI/调度成本，换取统一 SSA 给优化/JIT 的收益。

## 8. 限制、风险与整合注意

- 原型非生产：无 JIT、无寄存器 lowering 对照 VM（官方 `-joff` 作为寄存器字节码基线对比）、无完整 GC/弱表/coroutine/io/os/debug/ffi；错误位置与部分库边界未完全对齐。
- 保守 SSA 构造导致冗余 PHI（性能与 IR 体积成本）；不可达 merge 用 `RETURN` 终止以保证 verifier/数据流正确。
- 无官方 C 源码修改，因此对 arena `luajit3_test` 与 6 基准无功能/性能影响（仅新增文档/实验目录）；仍按任务要求确认 `make -j2` 与基线套件。
- 后续整合 #1092：统一 IR（XI-SSA）、JIT 记录器消费 PHI/块边界、builtins 迁移与差分 fuzzing、standalone bootstrap/loader、消除宿主 floor、PHI/槽位优化。
