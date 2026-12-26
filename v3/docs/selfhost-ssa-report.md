# #1092 Self-hosted VM / SSA 解释器原型报告（固定点/codec 增强后）

日期：2026-12-26  
范围：`v3/selfhost/` 纯 Lua 5.1 兼容原型；未修改官方 C 源码。
定位：**可运行垂直切片/教学级原型**，不是生产 VM，不声称是已发布的 LuaJIT 3.0。
当前分支 `v3/enhance-selfhost-phi` 在 fixedpoint/syntax 基础上补充 P1-2 优化：
确定性 trivial/dead PHI 清理与值 id 紧致重映射、VM 每前驱 PHI 参数计划缓存、
帧常量共享（不拷贝 `proto.consts`）及 bench 值一致性/统计断言。此前已具备：
确定性行号/元数据 dump、verifier 严格化、版本化二进制 IR codec v1、全模块
C0/C1/C2 固定点、stage3 使用 guest C2 编译 lib/vm/guest 测试并构造 VM2、codec
guest C2/VM0 smoke、负向固定点注入自检，以及文档纠偏。

## 1. 目标与交付

1. Lua 编写的前端（词法/递归下降 parser）→ AST → 作用域/upvalue → **SSA IR**
   （基本块、SSA 值、PHI 并行复制、循环携带 PHI、多返回值/vararg/命名 vararg、
   捕获局部 cell、表/元表、算术/比较/短路、`if/while/repeat/for`、错误/pcall，
   以及 v3 语法切片 `//`、位运算、复合赋值、命名 vararg、短 lambda）。
2. 可执行 **SSA IR 解释器** + 严格 **IR verifier** + 确定性文本 dump（含行号、
   确定性数字/字符串编码）+ 版本化确定性二进制 **IR codec v1**。
3. Lua 实现的 builtins 子集（base / string+有界 pattern / table / math），
   只捕获极小宿主 primitives（含 `string.format` 原生 formatter primitive）。
4. `bootstrap.lua` stage0..3：编译器/全模块固定点（C0/C1/C2）、stage3 用 guest C2
   构造嵌套 VM2、`--selfcheck`、`--fixedpoint-selftest` 负向注入。
5. 差分测试：16 guest 测试 + 3 host-only 测试（共 19 文件），宿主 default/`-joff`
   与 stage0..3 × default/`-joff` 输出逐字节一致；负例/参数错误/注入测试。

## 2. 前端与 SSA 编译

### 2.1 单一前端与语法范围

`compiler.lua` 是唯一 lexer/parser（无外部前端）：十进制/十六进制整数、字符串
转义（十进制 `\ddd` 等）、长字符串/长注释、行注释、标识符、Lua 5.1 中缀/一元运算、
表构造（数组/键/`[expr]`/尾部展开）、函数/方法定义、`local function`、`if/elseif/else`、
`while`、`repeat`、数值/泛型 `for`、`break/return`、`do`、vararg/多返回、`function a.b:c`、
调用语法糖。v3 语法切片已合入：`//`/`//=`、位运算（`& | ~ << >> ~>>` 及一元 `~`）、
复合赋值（`+= -= *= /= //= %= &= |= ~= <<= >>= ~>>= ..=`）、命名 vararg `...name`、
短 lambda `|params| -> expr`。其他 v3 方言（`const`/`continue`/`goto`/`?.`/`?:`/
hexfloat/数字下划线/`\x` 等）仍未实现，按子集明确报错。

解析负例对齐宿主：非 vararg 函数使用 `...`、`break`/`return` 后继续语句、非法
trailing statement、命名 vararg const 赋值/重声明、循环外 break、`^=`/`x + = 1`
等；诊断带 `chunk:line` 且不泄漏宿主源码路径。赋值按 Lua 求值顺序（先固定 LHS
基址/索引/upvalue 再 RHS）；数值 `for` step=0/-0/NaN 与宿主对拍。

### 2.2 AST → SSA IR

- 每个局部声明唯一 `decl.id`；作用域栈处理 shadowing；跨函数引用转 upvalue 链
  （`local` 或 `upval`）。被捕获局部标 `captured`。
- 非捕获局部用 `fs.env[decl.id]` 直接映射 SSA 值，无 MOVE；捕获局部用堆单元
  `CELLNEW/CELLGET/CELLSET`，闭包 `CLOSURE` 捕获 cell/upvalue；循环每轮重建 cell
  保证独立捕获。
- 常量在函数 finalize 时收集成 `1..nconst`（`nil` 显式占位，不依赖 `#`），值重映射
  为 `nconst+1..nvalues`。
- 控制流：`if/elseif/else` 分支汇合 `merge_env` 在值分歧处插入 PHI；`while/repeat/
  fornum/forin` 在头块对活跃变量建 PHI 并补回边；break/条件出口在 exit 汇合；
  所有分支终止的 merge 用不可达 `RETURN` 终结避免不可达前驱污染 PHI。
- **PHI 清理**：finalize 后做确定性清理：所有非 self 入参相同的 trivial PHI 转发到
  源值；无剩余使用的 PHI 删除；剩余值按升序紧致重映射到 `nconst+1..nvalues`，常量
  仍占 `1..nconst`。IR schema/布局不变，verifier 仍检查全部定义/支配/PHI 前驱。
- 表达式：`and/or` 用 CFG+PHI 返回操作数本身；表构造末项多返回用 `SETLISTM`；
  调用/返回末项 `multi` 展开；赋值/`for in` 用 `eval_explist_adjust`；括号截断单值。
- **行号**：语句 `stmt.line` 在 `compile_stmt` 设置 `fs.line`，`emit/terminate`
  写入 `ins.line`/`term.line`（部分合成终结符可能缺失，dump 归一 0）。仅语句级
  调试元数据，无变量名表。

## 3. IR verifier、确定性 dump 与 codec v1

### 3.1 指令/操作数布局

`opcodes.lua` 定义 49 个 opcode（数值 `O` + 顺序 `names`）：二元算术/比较/位运算/
`IDIV/CONCAT`、一元 `UNM/NOT/LEN/BNOT`、`TONUM/FORCMP`、`TUPLEGET/VARARG1/VARARGM/
VARGT`、`CELLNEW/CELLGET/CELLSET`、全局/upvalue、表读写/构造/`SETLISTM`、调用
`CALL0/CALL1/CALLM`、`CLOSURE`、终结符 `JMP/BR/RETURN`。所有操作数布局与 verifier/
dump/codec 共享一致定义。

### 3.2 verifier（`ir.lua`）

`verify(proto, O)` 递归检查 proto 及子 proto，返回 `true` 或 `false, err`（不抛宿主
traceback）：

- proto/debug 字段：`name`/`chunkname` 必须 string 且有长度上限；`nparams` 与
  `params` 长度一致且在 `LIMITS.params` 内；`nupvals`/`is_vararg` 合法；`consts`
  类型与索引、字符串长度；常量/值/块/指令/PHI/参数总量上限；proto 深度/总数、
  cycle/shared child 检测。
- 行号：`ins.line`/`term.line` 若存在必须为非负整数且 <= `LIMITS.line`（拒绝负/
  小数/NaN/字符串/超大/-0）；检查所有块含不可达块。
- 控制流/SSA：块 id 连续、终结符/目标、entry 无前驱、BR 目标不同、可达性、
  支配集迭代收敛、参数/PHI/指令 dst 唯一定义、全值定义无洞、同块先定义后使用、
  跨块支配、PHI 前驱完整性/唯一/可用性（含不可达结构检查）。
- 操作数布局：立即数范围（`TUPLEGET idx>=0<=immediate`、`TONUM kind 1..3`、
  `SETLISTM start 1..immediate`、`GETUPVAL/SETUPVAL`、`CLOSURE pidx`/srcs 数量与
  子 proto `nupvals`、src kind 0/1、call args、return vals、compound flag）。
- **opcode maps**：`normalize_ops` 校验 `O` 数值映射与 canonical `names` 数组完全
  一致（长度/顺序/无额外项、`O[name]==index`、无重复/未知），dump 使用规范 names；
  `same_opmap(a,b)` 同时比较 O 与 names（支持 module `{O,names}` 或裸 O + 可选 names）。

### 3.3 确定性 dump

`ir.dump(proto, O)` 输出：proto name/chunk（转义）、`nparams`/`vararg`/`nconst`/
`nvalues`/`nupvals`；常量表 `k<id>=<token>`；params；每块 PHI/指令/终结符（每项
带 `@<line>`，缺失与 0 均为 `@0`）；递归子 proto。数字编码：`nan`/`inf`/`-inf`/
`0`/`-0`/`0xhhhh...`（64-bit IEEE-754 位，NaN 规范化）；字符串编码：可打印 ASCII
原样，`"`/`\` 转义，其余字节 `\xNN`；避免宿主 `%q`/`tostring`/locale 差异。同时导出
确定性 32-bit FNV-1a `ir.hash`（纯 Lua 5.1，无 bit 库）用于固定点 hash 输出。

### 3.4 二进制 IR codec v1（`ir_codec.lua`）

API：`serialize(proto, O) -> bytes`（失败抛错）、`deserialize(bytes, O) -> proto |
nil, err`（不抛、应用 `ir.verify(proto,O)`）、`bind_ir(ir)` 供 guest 注入依赖、
`hash(bytes)` 辅助。默认宿主路径通过 `debug.getinfo` 自动加载相邻 `ir.lua`。格式完全
确定（大端整数、固定字段顺序、无 pairs 顺序依赖）：

```
magic(6)="LJ3IR\0", version=1 u32, schema=1 u32,
op_count u32, [opcode id u32, name length u32, name bytes]*, op_hash u32,
proto_root recursive payload, total_hash u32
```

proto payload：`name str, chunkname str, nparams u32, is_vararg u8(0/1), nupvals u32,
nconst u32, nvalues u32, consts[1..nconst] (tag nil/false/true/number(8B IEEE hi/lo,
NaN canonical)/string(len+bytes)), params u32..., blocks..., child protos...`。块：
`id`, `phis`(dst+args pred/val), `instrs`（每条：line flag+line u32、opcode u32、
按布局固定操作数；变长 args/vals 为 count+u32；multi 为 flag+u32；`CLOSURE`
srcs count+(kind u8+val/idx u32)），终结符（line flag+line、opcode、JMP target /
BR cond,t,f / RETURN vals+multi），子 proto 递归。

安全/限制：反序列化先检查输入是 string、长度 <= `MAX_BYTES=32MiB`、magic、总
hash，再解析 header（version/schema/op_count/opcode entries 与传入 O 名称+数值绑定、
opcode hash）；随后每个字段在按声明的 count/length 分配或循环前，按 `LIMITS` 与
剩余字节检查字符串长度、常量/参数/块/PHI/phi args/指令/call args/children 数量、
depth、累计预算（不按恶意声明值巨量预分配；已解析字段仍占用正常预算）；拒绝截断、
尾部多余（checksum 或根 proto 后 trailing）、任意 bitflip（total hash）、坏 tag、
未知/坏 opcode、bad flag/line/closure kind、count bomb/oversize/depth/cycle；
NaN 按 canonical 策略 roundtrip；`-0`/inf/二进制字符串位精确保留；成功解码后调用
`ir.verify(proto,O)`。序列化先用 `ir.verify` + `normalize_ops` 校验，输出同输入多次
/模式字节一致。stage3 在 VM0 上执行 C2 编译的 `ir_codec.lua` 做小 proto roundtrip
smoke（bound host `ir0` verify）。

## 4. SSA 解释器（`vm.lua`）

- 帧 `{closure, proto, vals, varargs, plans, block, prevblock, pc, tmp, ret_frame,
  ret_mode, ret_dst, line}`；`vals` 按 SSA id，但常量 `1..nconst` 不拷入帧，通过每
  proto 的共享 `__index = proto.consts` 元表从不可变常量表解析（verifier 保证 dst
  均 `> nconst`）；显式帧栈 `max_frames=10000`，guest→guest 调用不递归宿主栈；
  超限报 `stack overflow`。
- PHI 块入口并行复制：全部读入 `tmp` 再统一写回，交换依赖正确；每 proto 惰性构建
  并缓存 `block -> pred -> {src ids}` 与 dst 计划（存在 VM 弱键表中，不序列化/
  不改 dump/固定点），`enter_block` 直接按前驱查表更新 stats，避免逐 PHI 扫 args。
- 闭包身份用占位宿主函数 + 旁路 `closures`；guest 表普通表 + 旁路 `metatables`；
  nested VM 时弱表/GC 不独立（缺口）。
- 元方法：`__index/__newindex`、算术/位运算/`IDIV`/`CONCAT`/一元、`__eq`
  仅当双方同一 `__eq` handler 调用；`__lt`/`__le` 要求双方同一 handler，`__le`
  缺失回退 `not (b<a)` 且同一 `__lt` handler，否则 `attempt to compare ...`
  错误（不泄漏宿主路径）；`__call` 链上限 64；`__tostring`。
- 运行时错误：`rt_error` 优先 `chunk:line: msg`（当前语句/终结符行号；缺失时无
  前缀，内部 vm.lua/lib.lua chunk 过滤）；`pcall` 通过宿主重入捕获；完整 traceback/变量名仍缺。
- 尾调用：`TAILCALL` 终结符复用当前帧（仅单个未加括号 call 表达式；`return (f())` 截断为非尾），保留多返回/vararg/方法/__call，50k/100k 尾递归不增长帧；非尾深递归仍受 `max_frames=10000` 限制。
- Host reentry 预算：`V:call`/host callback 路径维护 `host_depth`/`max_reentry=256`，以 `pcall`+rethrow 保证错误路径恢复；pcall/元方法/sort/gsub 深递归可被 guest pcall 捕获为 `stack overflow`，错误后 VM 可继续使用，错误消息过滤内部 vm.lua/lib.lua 路径。
- `vm.stats` 可选统计 `instr/blocks/phi_blocks/phi_exec/calls/vm_calls/host_calls/
  frames/returns`，默认 nil。

## 5. Builtins（`lib.lua`）与库边界

- 捕获宿主 minimal primitives（头部清单）：type/tostring/tonumber/error/select/
  unpack/pcall/print/next/rawget/rawset/rawequal/collectgarbage、
  string.byte/char/sub/len/rep/**format**、math.floor/ceil/abs/sqrt/sin/cos/tan/
  asin/acos/atan/atan2/exp/log/log10/pow/fmod/modf/frexp/ldexp/huge/pi。
- base：`tostring`（`__tostring`/`__metatable`）、`tonumber`（base 2..36）、
  `error`（level 1 字符串加 guest 位置；level>=2 未完整解析）、`assert`、
  `pcall/xpcall`（xpcall 扩展参数不完整）、`pairs/ipairs/next`、raw*、unpack、
  setmetatable/getmetatable（保护）、select、collectgarbage、print。
- string：基本操作；case/reverse；有界纯 Lua **pattern**：class 集合/取反、
  capture（含位置 capture）、`%0/%1..%9` 替换与 `%1..%9` backref、`%b`、`%f`、
  量词、锚、gmatch/gsub（函数/表替换）；预算 `PAT_WORK_LIMIT=60000`、
  `PAT_DEPTH_LIMIT=180`（防失控，但无 memo，复杂合法模式可能比宿主更早报
  `pattern too complex`）。`string.format` 先校验 flags/宽度/精度及指令
  `%d/%i/%u/%o/%x/%X/%c/%s/%q/%e/%E/%f/%g/%G/%%`，实际格式化委托捕获的 native
  `string.format` primitive（保留 `%q`/`%e/%g`/NaN/Inf/-0/64-bit 回绕），显式拒绝
  `%a/%p` 等；`%s` 不调用 guest `__tostring`；错误剥宿主路径后加 guest 位置。
- table：`concat/insert/remove/sort/maxn`（remove 越界保持表、maxn 忽略非数字、
  sort 检测非法比较器报错不泄漏宿主栈）；math：primitives + min/max/确定性 LCG
  random/randomseed/mod。
- 缺口：无 coroutine/io/os/debug/ffi/bit/jit/utf8/buffer/package/load/loadfile/
  string.dump；无 guest GC/弱表/`__gc`/OOM 隔离；错误仅部分定位；pattern/format
  完整替代未完成。

## 6. Bootstrap、全模块固定点与 stage3 C2/VM2

### 6.1 用法与 stage 保证

```sh
./v3/selfhost/run_tests.sh
./src/luajit v3/selfhost/bootstrap.lua --stage 2 --selfcheck --run tests/03_loops_phi.lua
./src/luajit v3/selfhost/bootstrap.lua --stage 3 --selfcheck --run tests/*.lua
./src/luajit v3/selfhost/bootstrap.lua --fixedpoint-selftest --quiet
```

- **stage0**：宿主 `compiler0` 编译 guest → IR，宿主 Lua 运行 VM0 解释。floor：宿主
  LuaJIT + lib primitives。
- **stage1**：宿主编译 `compiler.lua` → C0；VM0 执行 C0 得 C1；C1 编译 `opcodes.lua`
  → `op1`（host ir0/O0 验证）→ VM 执行得 `OM1`（O1+names）；`ir.same_opmap(O0, OM1)`
  比较 O 数值 AND names；C1 编译 guest 测试；proto 用 host ir0 对 O0+OM1 验证。
- **stage2**：C1 编译 `compiler.lua` → C1p（验证 O0+OM1）→ VM 执行得 C2；C2 编译
  `opcodes.lua` → OM2/O2（O+names 对拍 OM1/O0）→ 编译 `compiler.lua` → C2p（用
  O0+OM1+OM2 验证）。比较 `C0==C1p==C2p`（编译器固定点）与 **全模块固定点**：
  按顺序 `opcodes.lua, ir.lua, lib.lua, vm.lua, compiler.lua`，分别由 C0（host
  compiler0+O0）、C1（O1）、C2（O2）编译；每个 proto 用 host ir0 对 host O0 和
  guest O1/O2 maps 验证；对三代文本 dump 计算 bytes 与 `ir.hash` 并要求完全相等；
  per-module 打印 `fixedpoint <mod> ok (C0==C1==C2 bytes=<n> hash=<h>)`，汇总
  `all-module fixed point ok`；opcodes O 数值+names 再三方对拍。C2 编译测试。
- **stage3**：与 stage2 相同 C0/C1/C2 与全模块固定点；随后 **只用 C2.compile**
  （不调宿主 compiler0）编译 `lib.lua`、`vm.lua` 和 guest 测试；VM0 执行 C2 编译的
  lib/vm IR（来自全模块结果复用）得到 lib 模块/VM 模块，`vmm.new(libm, OM2)`
  传入 guest 编译 O2/names 模块构造 VM2；C2 编译的测试 IR 在 VM2 上执行；另外在
  VM0 上执行 C2 编译的 `ir_codec.lua` roundtrip smoke（bind host ir0）。log
  `compiler=C2+nestedVM`；run_tests 断言 per-module/all-module fixed point、nested
  VM2、guest codec smoke、无 `compiler0`。
- **`--selfcheck`**：默认 stage2；仅允许 stage2/3；校验 O+names、C0==C1p==C2p、
  全模块固定点，任何不匹配非零退出。**`--fixedpoint-selftest`**：快速构建 C1，
  故意改 `opcodes.lua` 源码（`"ADD"`→`"AXD"`）和一代 proto 的一条 `ins.line`，
  验证共用固定点比较函数分别报 module/line mismatch（正常配置应拒绝，自检成功
  输出 detected ok）。run_tests 对 default/-joff 均运行并断言。

### 6.2 宿主 floor 与 stage3 限制

宿主 `luajit` 驱动 + `loadfile/io.open/os/arg` 读源码；`lib.lua` 捕获的 primitives
仍来自外层运行时；stage3 中 VM0 解释器自身仍是宿主 Lua 运行，VM2 由 VM0 执行
C2 编译的 lib/vm IR 构造；guest codec smoke 的 `verify` 绑定宿主 `ir0`。无
standalone ELF/C seed loader/独立 runner、无 `--from-ir` 独立产物启动、无完整
guest GC/builtins/TCO。全模块固定点范围是 IR 生成确定性（C0/C1/C2 dump/hash 相等
+ verifier），不是消除宿主编译器的完整 binary bootstrap。

## 7. 验证与测试计数（本机实测）

本机 `/workspace/luajit3/integ/src/luajit`，所有运行串行并加 flock/timeout：

- 测试文件 **19**：guest 差分 **16**（`01..13`、`16_v3_syntax.lua`、
  `18_phi_semantics.lua`、`19_stack_tco.lua`）+ host-only **3**（`14_verifier_bad_ir.lua` 64 checks、
  `15_compiler_negative.lua`、`17_ir_codec.lua` 49 checks）。`run_tests.sh` host-only
  分类不送入 guest 编译。
- host 默认 JIT 与 `-joff` 跑 16 guest 测试输出逐字节一致（当前 391 行）；
  host-only 各自 default==-joff。
- stage0..3 × default/`-joff` 16 guest 输出与宿主一致；stage2/3 打印 per-module +
  all-module fixedpoint ok（5 模块，dump bytes/hash 动态计算，不硬编码）；stage2/3
  selfcheck 报 C0==C1p==C2p；stage3 报 `nested VM2 built`、`C2-compiled
  lib.lua+vm.lua IR`、`guest C2/VM0 ir_codec smoke ok`、`compiler=C2+nestedVM`。
- 负例：stage0/1/2/3 编译失败（非 vararg `...`、trailing、break 等）非零/无 stdout/
  诊断正确/无宿主 traceback/compiler 路径；bootstrap 参数负例；fixedpoint
  module+line mutation selftest（default/-joff）；standalone `--selfcheck --quiet`。
- P1-2+P1-1(TCO/reentry) 后一轮完整 `run_tests.sh` 全部通过，总耗时约 469s（含 stage3 codec smoke；stage0 0.787/0.938s，
  stage1 4.014/6.582s，stage2 31.104/50.095s，stage3 104.770/177.713s，按 default/`-joff`，
  具体以每次 stderr elapsed 为准）；全模块固定点仍为 C0==C1==C2（5 模块），
  compiler C0==C1p==C2p。
- 语料：`16_v3_syntax.lua` 覆盖 `//`/位运算/复合赋值/元方法第三参/命名 vararg/短
  lambda；`17_ir_codec.lua`（49 checks）覆盖 5 模块生成 proto、edge constants、复杂 CFG/PHI/
  closures/多返回/vararg roundtrip+执行、截断/bitflip/oversize/bad tag/坏 opcode/
  count bombs/version/schema/opcode map/hash 拒绝、重复 serialize；`18_phi_semantics.lua`
  覆盖 dead/trivial PHI、swap/parallel assignment、嵌套控制流、闭包捕获循环变量、
  break/repeat、多返回/vararg/table 展开；`14` 覆盖 verifier 行/字段/names/dump 行
  灵敏度/资源上限；`15` 覆盖 parser 负例/v3 语法错误/运行期行号；`01..13` 覆盖
  语义/库/pattern 差分/压力。

## 8. 基准与 SSA 开销（P1-2 实测）

`bench.lua --stats` 串行测 host JIT/`-joff` vs SSA JIT/`-joff`，打印静态/动态 PHI、
`phi_exec`、frames 等计数并断言四模式结果值一致。P1-2 后实测（本机串行 flock，
不同运行有波动）：

| 基准 | host_jit | host_off | ssa_jit | ssa_off | ssa_jit/host_jit | ssa_jit/host_off | ssa_off/host_off |
|---|---:|---:|---:|---:|---:|---:|---:|
| fib(22) | 0.000443s | 0.001372s | 0.091955s | 0.227657s | 207.7× | 67.0× | 165.9× |
| numloop 100k | 0.000505s | 0.001772s | 0.048879s | 0.228899s | 96.8× | 27.6× | 129.1× |
| tableloop 20k | 0.000287s | 0.000741s | 0.017579s | 0.085173s | 61.2× | 23.7× | 115.0× |

动态/静态计数（单工作单元）：`numloop(100k)` 500,013 instr / 300,004 blocks /
300,003 phi_exec（基线 700,012，-57.1%）/ 6 static phis（基线 19）；`tableloop` 180,618
instr / 80,005 blocks / 80,003 phi_exec（基线 280,018，-71.4%）/ 7 static phis
（基线 32）；`fib(22)` 257,919 instr / 143,285 blocks / 2 phi_exec（基线 9）/ 57,314
frames。SSA 时间相对 P1-2 前约：fib -36.8%/-10.4%，numloop -21.6%/-19.5%，
tableloop -30.8%/-22.4%（ssa_jit/ssa_off），无 SSA 回退。绝对倍率主要来自纯 Lua
单文件解释器/块分发；后续槽合并、分派表/线程化解释器、非 PHI DCE 仍可继续优化。

## 9. 限制、风险与后续

- 非生产：已实现 TAILCALL TCO 与 host_depth/max_reentry=256 重入预算（可捕获错误并恢复），但仍缺完整错误/调用栈 traceback/变量名/error level>=2、完整 guest GC/弱表/__gc/OOM、coroutine/io/os/debug/ffi/bit/jit/utf8/buffer/package/load/string.dump、pattern/format 非完整纯 Lua；嵌套 VM2 性能与宿主栈路径仍受 VM0 floor 限制。
- v3 方言仍为切片；完整方言/更多库边界/类型化 IR/统一 XI-SSA 未做。
- 全模块固定点/VM2 仍依赖宿主 Lua 驱动/VM0/primitives；本原型无 standalone C seed/ELF/
  IR loader/独立 guest bootstrap；codec guest smoke verify 仍绑定 host ir0。
  （仓库另有 seed M0a/M0b 独立 ELF 垂直切片 `v3/kernel/`+`v3/seed/`：M0a 归档
  guest-specialized CFG 生成切片，M0b 当前默认为通用数据驱动 IR VM 引擎（多函数/
  调用帧/多返回/闭包/upvalue/递归 cap 256），但都不是本 selfhost VM 的官方字节码
  loader/固定点 bootstrap，也未淘汰 `dasc`；详见 `SELFHOST_SEED_M0*.md`。）
- codec v1 为固定 schema，拒绝不同 opcode 编号 map（不迁移重编号）；无压缩/流式/
  完整 fuzz/ASan 覆盖；OOM/恶意构造虽有分配前长度/数量/深度检查，仍非生产安全审计。
- P1-2 已实现 PHI 清理/计划缓存/帧常量共享/bench 值校验；仍无非 PHI 死代码
  消除、块合并、槽合并、线程化解释器/JIT、性能 CI 阈值；测试与 benchmark 需保持
  串行/timeout/外部 flock；CI 中 selfhost 仍为原型门禁而非完整 #1092 交付。
