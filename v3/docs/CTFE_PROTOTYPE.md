# #1092 Compile-Time Evaluation (CTFE) 原型（`v3/ctfe/`）

> 实验原型，**不是完整 CTFE/宏系统**，不修改官方 C 源码、不改字节码/VM，
> 也不声称已完成 #1092 的编译期求值全部目标。本文档说明当前沙箱求值器的设计、
> 支持子集/拒绝项、安全与资源模型、如何用于编译期常量折叠，以及与完整 CTFE/
> 宏系统/selfhost 的后续集成路径。

相关文件：

| 路径 | 内容 |
|---|---|
| `v3/ctfe/ctfe.lua` | 纯 Lua 5.1 兼容模块 + CLI（约 1700 行，无 C 改动） |
| `v3/ctfe/README.md` | 快速上手、API 摘要、限制默认值 |
| `v3/ctfe/examples/pure_chunk.lua` | 只读 `evalfile` 示例（纯 chunk，无宿主访问） |
| `test/v3/ctfe_core.lua` | 核心回归测试（默认与 `-joff`） |
| `test/v3/ctfe_memory.lua` | 内存/输出预算与分配器限额清理测试（报告 112 checks，默认与 `-joff`） |
| `v3/docs/CTFE_PROTOTYPE.md` | 本文档 |

## 1. 设计概览

原型把“不可信/纯常量源码”交给**宿主解析器**编译，再在一个**每次求值全新创建**的
受限环境中执行；所有宿主能力都被白名单包装拦截，并使用宿主 debug hook、分配器限额
和结果序列化校验来约束资源。

```
source string
   │  (host loadstring: 接受 v3 语法 //, 位运算, 复合赋值, const, 短函数, 命名 vararg)
   ▼
compiled guest function (jit.off recursive)
   │  setfenv(fn, empty proxy env)
   ▼
fresh sandbox libs: pure base/math/string/table wrappers (closures over state)
   │  host string metatable __index temporarily -> sandbox string table
   │  debug count/call hook (limits, recursion), allocator limit + mem check
   ▼
packed results ──► validate + deterministic serialize (Lua literal / JSON)
   │
   ▼
cache (optional) / CLI / API return values
```

关键点：

1. **独立沙箱环境**：每次 `eval` 创建空的 `env` 表，通过 `__index` 只读暴露白名单
   全局；`__newindex` 拒绝任何全局赋值（包括写已有全局）。`libs` 表及所有包装函数
   都是本次求值新构造的，guest 修改 `math`/`string`/`table` 的字段不会泄漏到下一次
   求值或宿主。
2. **后端解析、前端白名单**：直接用宿主 `loadstring` 解析源码，因此自动支持本分支
   的 v3 语法（`//`、`& | ~ << >> ~>>`、复合赋值、`const`、短函数、命名 vararg），
   但执行环境只含纯函数包装；`v3/ctfe/ctfe.lua` 自身保持 Lua 5.1 兼容。
3. **宿主访问隔离**：宿主 `io/os/debug/ffi/require/dofile/load*/collectgarbage` 等
   不作为 guest 全局存在；复杂函数不是直接暴露宿主 C 函数，而是受 `guard(state)`
   保护的 Lua 包装闭包。宿主原始 primitive 被模块 `local` 捕获，guest 无法通过环境、
   upvalue 或 debug 取得。字符串方法查找通过临时重定向宿主 string 元表 `__index`
   到沙箱 string 表，避免 `("").dump` 绕过全局 `string` 白名单访问宿主
   `string.dump`。
4. **资源模型**：`debug.sethook` 计数 hook 执行步数/CPU 时间/内存检查；call hook 扫描
   guest 栈深度限制递归；宿主 v3 GC 分配器限额（`collectgarbage("allocated")` /
   `setallocatorlimit`）在求值期间设置临时上限并在清理时恢复，旧二进制无该 API 时
   回退到 `collectgarbage("count")` 差值检查；结果校验/序列化再施加字符串和输出
   大小上限。
5. **guest JIT 关闭**：`jit.off(fn, true)` 关闭整个 guest 原型树（含运行时创建的嵌套
   closure），使 debug 计数 hook 在默认 JIT 与 `-joff` 下都可靠触发且语义一致；否则
   LuaJIT 可能在热循环 trace 后不再稳定触发 hook。
6. **确定性输出**：结果先经可序列化校验（标量/无环 table、标量 key、无 metatable），
   再由自己的确定性序列化器输出 Lua literal / JSON（不依赖 `v3/serializer` 分支，
   合并后可作为可选编码适配层）。

## 2. API / CLI

```lua
local ctfe = dofile("v3/ctfe/ctfe.lua")   -- 或 require("v3.ctfe.ctfe")

local v = ctfe.eval("1 + 2 * 3")           -- 7（表达式或 chunk，默认 auto）
local p = ctfe.eval_pack("return 1, nil, 3")
local t, msg = ctfe.evalfile("v3/ctfe/examples/pure_chunk.lua") -- 只读文件
local pure, why = ctfe.is_pure("io.open('/tmp/x', 'w')")        -- false, 原因
local lit = ctfe.fold("(7 // 2) + (5 & 3)")                    -- "4"
local s = ctfe.serialize({ b = 2, a = 1 })                     -- '["a"]=1,["b"]=2' 包在 {}
local j = ctfe.to_json({ 10, 20, 30 })                         -- "[10,20,30]"
```

完整 API：

| API | 说明 |
|---|---|
| `ctfe.eval(source, opts)` | 求值表达式或 chunk，返回所有结果值；失败抛可捕获 Lua 错误（`pcall` 可捕获）。 |
| `ctfe.eval_pack(source, opts)` | 同上，返回 `{ n = ..., [1..n] = ... }`，保留 `nil`/零返回值。 |
| `ctfe.evalfile(path, opts)` | 只读（`"rb"`）打开源码文件，限制 `max_source` 字节后交给 `eval`。 |
| `ctfe.is_pure(source, opts)` | 在沙箱中求值且结果可序列化则 `true`；否则 `false, reason`。它是**动态沙箱可求值性检查**，不是完整静态纯性分析。 |
| `ctfe.fold(source, opts)` | 求值并要求恰好 1 个结果值，返回确定性 Lua literal 字符串（用于常量折叠）。 |
| `ctfe.serialize(value, opts)` | 标量/无环 table -> 确定性 Lua literal。 |
| `ctfe.to_json(value, opts)` | 确定性 JSON（数组/字符串 key 对象；非有限数/环/非字符串对象 key 报错）。 |
| `ctfe.dump(...)` | 各参数序列化后以 `\t` 连接。 |
| `ctfe.new(defaults)` | 独立 evaluator 对象（自己的默认 opts、cache、`stats`、`clear_cache`）。 |
| `ctfe.clear_cache()` | 清空 `opts.cache = true` 使用的模块级缓存。 |

选项（默认值）：

| 选项 | 默认 | 含义 |
|---|---:|---|
| `mode` | `"auto"` | `auto` 先尝试表达式（`return <src>`），失败再按 chunk；`expr`/`chunk` 强制模式。 |
| `name` | `"=ctfe"` | `loadstring` chunk 名（错误定位/debug source）；`evalfile` 默认 `@path`。 |
| `max_steps` | `200000` | VM 指令预算（count-hook 量化）；`false` 关闭。 |
| `max_time` | `1.0` | CPU 秒（`os.clock`）；`false` 关闭。 |
| `max_depth` | `64` | 活跃 guest 调用帧上限（含顶层 chunk；非尾调用）；超出报错。 |
| `max_mem` | `1048576` | guest 分配字节预算；`false` 关闭。 |
| `max_string` | `65536` | 安全字符串 API/结果校验的最大字符串字节数。 |
| `max_output` | `65536` | 结果序列化输出总字节预算。 |
| `max_source` | `262144` | 输入源码/`evalfile` 文件最大字节数。 |
| `max_values` | `128` | 单次调用/返回/`unpack`/`pcall` 结果值数量上限。 |
| `jit_off` | `true` | 关闭 guest 原型树 JIT，保证 hook 与 `-joff` 一致性。 |
| `cache` | `false`（模块） / `true`（`ctfe.new`） | `true` 用模块缓存；table 作为显式缓存表；`false` 关闭。 |
| `cache_entries` | `128` | 缓存条目上限（满时清空，原型策略）。 |

CLI：

```sh
luajit v3/ctfe/ctfe.lua -e '1 + 2 * 3'
luajit v3/ctfe/ctfe.lua -e 'local s=0; for i=1,10 do s=s+i end; return s'
luajit v3/ctfe/ctfe.lua --fold 'string.rep("ab", 3)'
luajit v3/ctfe/ctfe.lua --json -e 'return {10, 20, 30}'
luajit v3/ctfe/ctfe.lua -f v3/ctfe/examples/pure_chunk.lua
luajit -joff v3/ctfe/ctfe.lua -e '7 // 2'
# 资源选项：--steps N --time SEC --depth N --mem BYTES --string BYTES --output BYTES
```

CLI 成功时打印序列化结果（多返回值以 `\t` 分隔）；失败向 stderr 输出 `ctfe: ...`
并退出 1。

## 3. 支持的子集

### 3.1 值 / 表达式 / 语法

- 值：`nil`、`boolean`、`number`（LuaJIT double/整数边界原样保留，含 NaN/±inf/-0）、
  `string`、无 metatable 的 `table`；可在内部使用 guest 函数/closure（但不能作为最终
  结果返回，见拒绝项）。
- 运算符：`+ - * / // % ^`、一元 `-`、比较 `== ~= < <= > >=`、逻辑 `and or not`
  （严格短路）、连接 `..`、长度 `#`、索引/调用/方法调用。
- v3 语法（由宿主解析）：`//`/`//=`、位运算 `& | ~ << >> ~>>` 及其复合赋值、
  复合赋值（`+= -= *= /= %= ..=` 等）、`const`、短函数 `|x| -> ...`、命名 vararg
  `...va`（`va.n`/`va[i]`）。位运算语义由宿主 VM 提供并与 `-joff` 一致。
- 数值语义：不做额外重写；NaN/浮点/整数边界与宿主表达式逐项比对（测试见
  `ctfe_core.lua` 第 7 节）。

### 3.2 语句 / 控制流 / 函数

- `local`、`local function`、函数定义/方法定义、`if/elseif/else`、`while`、
  `repeat ... until`、数值 `for`、泛型 `for`（`pairs`/`ipairs`/`string.gmatch`）、
  `break`、`return`（含多返回值展开）、`do` 块。
- 纯函数调用、闭包/upvalue、递归（受 `max_depth`/`max_steps` 约束）、多返回值、
  普通 `...` 与 v3 命名 `...name` 的安全子集；`select`/`unpack`/`pcall`/`xpcall`
  返回值数量受 `max_values` 限制。
- 数组/键值/混合 key 表构造、字段/数组读写、`#`、`rawget/rawset/rawequal`。

### 3.3 纯库白名单

只提供以下重新包装的纯函数子集（宿主原始函数不直接暴露）：

- **base**：`type`、`tostring`（仅标量；table/function 拒绝，避免地址不确定）、
  `tonumber`、`assert`、`error`、`pcall`、`xpcall`、`select`、`unpack`、`next`、
  `pairs`、`ipairs`、`rawget`、`rawset`、`rawequal`、`_VERSION`。
- **math**：`abs acos asin atan atan2 ceil cos cosh deg exp floor fmod frexp ldexp
  log log10 max min modf pow rad sin sinh sqrt tan tanh` 与 `pi`/`huge`。
- **string**：`len byte char sub rep lower upper reverse find match gmatch gfind gsub
  format`；`format` 仅接受标量参数；字符串结果受 `max_string` 限制。
- **table**：`concat insert remove sort maxn getn unpack`。
- 明确不提供 `math.random`/`randomseed`（确定性原因）、`bit` 库（使用 v3 原生位运算
  符）、`string.dump`、`string.buffer`、`collectgarbage` 等。

### 3.4 结果可序列化

- `eval` 返回多值前会校验：每个结果必须是标量或无环 table；table 无 metatable，
  key 只能是 number/string/boolean（非 NaN），值递归可序列化；函数/cdata/userdata/
  thread/环表/table key 等拒绝。
- 序列化器（`0891dc4` 后增加确定性预算）：在构建 Lua literal/JSON 字符串前按
  quoted/escaped 长度累加 `max_output` 预算并统一 limit 错误，避免先构造超大中间
  字符串再检查；`serialize`/`to_json`/`dump`/`eval` 结果路径共用该预算。
  table key 按类型顺序（number < string < boolean）排序；number 用 `%.17g` 保证
  roundtrip，NaN/±inf/-0 输出 `(0/0)`/`(1/0)`/`(-1/0)`/`(-0.0)`；string 按字节转义
  （含 NUL/高字节）；`ctfe.fold` 直接返回该 literal。
- `ctfe.to_json` 提供自己的确定性 JSON（数组或字符串 key 对象，key 排序，空表编码
  为 `[]`，数字用 `%.17g`）；不强制依赖 `v3/serializer/json.lua`，保留独立实现。
- 与 `v3.serializer` 的关系：`v3/serializer/envelope.lua` 提供版本化信封 v1
  （magic/version/schema/length/ADLER-32），可包装 JSON 文本；`test/v3/serializer_fuzz.lua`
  在支持子集内校验 `ctfe.to_json`/`ctfe.serialize` 与 `v3.serializer.json`/信封的
  一致性和确定性（不在 CTFE 中强制引入信封或改造不支持的数值/编码差异）。

## 4. 明确不支持 / 拒绝项

1. **宿主/副作用全局**：`io`、`os`、`debug`、`ffi`、`require`、`package`、`coroutine`、
   `jit`、`bit`、`print`、`module`、`arg`、`_G`、`gcinfo`、`collectgarbage`、
   `dofile`、`loadfile`、`loadstring`、`load`、`newproxy`、`getfenv`/`setfenv`、
   `getmetatable`/`setmetatable` 全部不存在；访问即报
   `ctfe: disallowed global '<name>'`。
2. **全局赋值**：任何 `x = ...` / `function g() ... end` 等全局写都报
   `ctfe: global assignment disallowed`；只允许局部变量、参数和本地 table 状态。
3. **`string.dump`**：沙箱 string 表无 `dump` 字段；字符串方法查找也被临时重定向到
   沙箱表，因此 `("x").dump` 也不能访问宿主 `string.dump`。
4. **metatable / userdata / cdata / coroutine / FFI / cdata 运算**：不提供
   `setmetatable`/`getmetatable`/`newproxy`；不能创建或返回 cdata/userdata/thread；
   元表、`__index`、弱表、`__gc` 均不支持。table 结果含 metatable 会被序列化器拒绝。
5. **函数结果**：guest 内部可定义/调用闭包，但返回值/表字段中的 function 属于
   不可序列化值，`eval` 会报错（`is_pure` 返回 false）。
6. **非确定性操作**：`tostring`/`string.format` 对 table/function 拒绝（地址不确定）；
   `math.random` 不提供；依赖 `pairs` 遍历顺序的 guest 结果不保证跨运行顺序一致
   （序列化器对 table key 排序，但 guest 自身若累加顺序敏感需用确定遍历）。
7. **完整内存/时间抢占**：纯宿主 C 包装调用（如一次 pattern/`table.sort`）在进入前/
   返回后检查限制，不在 C 内部逐指令抢占；默认 `max_mem` 通过宿主分配器限额兜底，
   但 `max_mem=false` 时不保证阻止单次超大 C 分配（例如极端的 pattern 输入）。
   `string.rep` 等已在分配前做大小预检。
8. **递归语义边界**：`max_depth` 按活跃 guest Lua 栈帧计数（含顶层 chunk）；LuaJIT
   尾调用优化会消除旧帧，因此无限尾递归不触发深度错误，由 `max_steps`/`max_time`
   兜底；命名 vararg 源码使用 count-only 递归扫描，深度检查粒度受 hook quantum 影响。
9. **指令/内存计数近似**：`max_steps` 为 count-hook 量化单位，允许至多一个 quantum
   （10/100 条指令）的有界超调；`max_mem` 基于活跃分配字节近似并给错误/结果处理保留
   2048 字节 host 余量；`max_string` 对库 API 输入/输出与最终结果强制，guest 原生
   `..` 的中间大字符串主要由 `max_mem`/结果校验约束。
10. **非 OS 级隔离**：这是同一宿主进程内的协作式 Lua 沙箱（依赖 LuaJIT debug hook、
    string 元表临时保存/恢复、分配器限额保存/恢复），不提供进程/文件系统/网络隔离，
   也不防御宿主解析器/VM 自身 C 内存安全漏洞；不可信生产源码应再加 OS 沙箱。
11. **无宏语法 / 无编译器接入 / 无持久化缓存**：没有 `ctfe(...)` 宏语法、AST 替换、
    C 编译器 pass 或字节码常量落盘；缓存仅进程内成功结果（键含源码/模式/名称/限制），
    `clear when full` 简单策略，无跨进程持久化/依赖失效。
12. **非完整 CTFE**：没有完整静态求值、效应系统、依赖图、模块级编译期执行、跨平台
    位宽/FFI 支持、`v3/selfhost` 集成或自托管求值器。

## 5. 安全与资源模型细节

### 5.1 环境与隔离

- `build_sandbox(state)` 每次求值创建全新 `libs`、`strlib`、`tablib`、`mathlib` 和
  包装闭包；`env` 是空表，metatable 的 `__index` 只从 `libs` 白名单读取，缺失即抛
  `disallowed global`；`__newindex` 一律抛 `global assignment disallowed`。
- 所有包装函数调用 `guard(state)`（时间/内存/已中止检查）并在执行后再次检查；对
  可能产生大量返回值/字符串的 API 做参数/结果预检（`rep` 长度乘法、`byte` 范围、
  `unpack`/`pcall` 结果数、`string.char` 个数、`format` 标量参数等）。
- 宿主 `string` 元表：求值前保存 `debug.getmetatable("")`（通过捕获的
  `getmetatable`）的 `__index`，设为沙箱 `strlib`；清理时恢复原值。这样 guest
  `("x"):upper()` 走沙箱包装，而 `("x").dump` 不可达宿主 `string.dump`。
- 宿主原始函数/表/io 对象全部保存在模块 `local` upvalue 中，不作为 guest 值暴露；
  `libs` 内所有函数都是包装闭包，guest 无 `debug`/`getfenv` 无法读 upvalue。
- 每次求值固定 `jit.off(fn, true)`（递归关闭子原型），避免 trace JIT 使 debug
  count hook 失效或造成默认 JIT/`-joff` 行为差异。

### 5.2 限制与错误

- **步骤**：`debug.sethook(hook, mask, quantum)`；默认 quantum 100，若 `max_steps <
  1000` 则 10（LuaJIT 在 count=1 时 hook 抛错有展开 quirk，故下限 10）。每次 count
  事件累加 quantum 并检查 `> max_steps`。因此实际执行最多约 `max_steps + quantum - 1`。
- **时间**：`state.deadline = os.clock() + max_time`，在 count 事件和每个包装调用
  `guard` 时检查。
- **递归**：普通源码启用 call hook：仅当被调函数 `debug.getinfo(2,"S").source` 等于
  guest chunk source 时扫描所有栈层，统计同 source 的 guest 帧数并检查 `> max_depth`。
  **LuaJIT 已知交互**：v3 命名 vararg 函数在 debug call hook 下固定参数会变成 nil，
  因此源码静态检测到 `...name`（`%.%.%.[ \t\r\n]*[%a_]`，宁可误判安全）时改用
  count-only hook（mask `""`）并在每个 count 事件扫描栈深度；仍能正确执行命名
  vararg 并限制非尾递归深度。
- **内存**：
  - 若宿主有 v3 GC API（`collectgarbage("allocated")`/`getallocatorlimit`/
    `setallocatorlimit`），在 guest 调用前记录 baseline，把宿主 allocator limit 设为
    `baseline + max_mem + 2048`（若原有更低限额则取 min），求值后恢复原限额；
    count 事件和 `guard` 用 `allocated - baseline > max_mem` 做精确到 hook 粒度的检查。
  - 否则退化为 `collectgarbage("count") * 1024` 差值检查。
  - 复合包装调用内发生分配器限额错误会转成 `ctfe: limit exceeded: memory limit`
    并标记不可被 guest 捕获。
- **字符串/输出/源码/值数**：`max_string` 在安全字符串包装输入/输出预检和结果
  序列化校验；`max_output` 在结果序列化预算中累计（含逗号分隔）；`max_source` 在
  `eval`/`evalfile` 入口检查；`max_values` 限制返回值/unpack/pcall 结果数。
- **错误语义**：
  - 普通 guest 错误（`error`、运行时错误、沙箱 `disallowed global`、编译错误）是普通
    可捕获错误：宿主 `pcall(ctfe.eval, ...)` 和 guest 自己的 `pcall`/`xpcall`（对
    非资源错误）都能捕获；`xpcall` 处理器可转换错误值。
  - 资源超限会设置 `state.aborted` + `abort_msg` 并抛出
    `ctfe: limit exceeded: ...`；包装的 `pcall`/`xpcall` 检测到 `state.aborted` 会
    立即重新抛出，**guest 不能吞掉超限错误继续执行**；宿主 `pcall` 可正常捕获最终
    错误。
  - 每次求值用受保护 setup/cleanup 路径恢复：debug hook（恢复宿主原有 hook/mask/
    count）、string 元表 `__index`、allocator limit、`state.finished/active`；即使
    编译/运行时/资源错误也会清理（测试覆盖）。

### 5.3 缓存 / 确定性

- 模块级 `opts.cache=true` 使用 `ctfe._cache`，`ctfe.new()` 默认自带对象缓存；也可
  传入 table 作为缓存表。缓存键包含源码、`mode`、`name`、各限制值和 `jit_off`，
  仅缓存成功结果；不同限制不会错误命中。
- 缓存条目保存结果的深拷贝（带 memo，保留结果内部共享子表别名）和序列化 literal；
  命中时再次深拷贝返回，调用者修改返回值不会污染缓存；缓存满时整体清空（简单原型
  策略）。
- 序列化结果确定性：table key 排序、整数/浮点统一 `%.17g`、NaN/±inf/-0 和二进制
  字符串转义可控；`ctfe.new().stats` 记录 hits/misses/evals/errors 便于演示。

## 6. 如何用于编译期常量折叠

当前原型是**独立模块/CLI**，尚未改 C 解析器/编译器；但提供了可直接接入折叠 pass 的
最小 API：

```lua
-- 1) 折叠单个纯表达式为 Lua literal；失败/超限抛错，调用方回退原表达式。
local ok, lit = pcall(ctfe.fold, "1 + 2 * 3")          -- ok=true, lit="7"

-- 2) 先判断可纯求值，再决定是否替换。
if ctfe.is_pure("string.rep('ab', 3)") then
  local folded = ctfe.fold("string.rep('ab', 3)")      -- '"ababab"'
end

-- 3) 缓存/确定性：同一输入与限制返回相同 literal。
local ev = ctfe.new({ cache = true })
local a = ev.fold("(2^10) + (7 // 2)")
local b = ev.fold("(2^10) + (7 // 2)")                -- 命中缓存，a == b == "1027"
```

**接入折叠 pass 的原则**（避免改变运行语义）：

1. 只折叠确定纯、无副作用、无外部依赖的常量表达式/chunk；不可求值、有宿主访问、
   有未支持结构、超限或结果不可序列化时**保留原表达式**，不要把它变成编译期错误
   （除非语言/宏显式要求）。
2. `ctfe.fold` 输出的是可重新解析的 Lua literal；NaN/±inf/-0 由 `(0/0)`/`(1/0)`/
   `(-1/0)`/`(-0.0)` 表达，避免折叠改变错误/NaN/符号零语义。不能折叠出 guest 函数/
   元表/cdata/环表（`.fold` 已拒绝）。
3. 折叠失败/超限必须回退运行时求值；错误与资源上限不应变成新的编译期失败，除非
   调用方（宏系统）显式选择“编译期必须成功”。
4. 缓存键需包含源码/模式/宿主语义版本（本原型键含 `name`/限制/`jit_off`）；后续
   接入编译器时可给 literal 附加来源 span/版本，注意 `pairs` 等顺序敏感表达式不应
   折叠，或应在静态分析阶段拒绝。
5. 折叠结果可用于现有 parser 常量池/`foldarith`/`foldbitop` 之后的扩展（字符串结果、
   table 字面量、纯函数调用等），或作为宏展开后的常量参数；当前原型只演示 API，
   并未自动替换编译产物中的常量。

## 7. 与完整 CTFE / 宏系统 / selfhost 的后续集成路径

1. **C 解析器/常量折叠接入（小步）**：在官方 parser 现有 `foldarith`/`foldbitop`
   旁增加可选/opt-in 的“安全纯常量表达式折叠”调用，只对无副作用标量/字符串/长度/
   比较/位运算/简单控制流子集调用等价逻辑；保留原错误路径与诊断 span；默认关闭或
   严格保守，保证 bytecode 兼容和 `-joff` 一致。随后可把 `ctfe.fold` 的 literal
   注入常量表并做 roundtrip 校验。
2. **显式 CTFE / 宏协议**：在语言层定义 opt-in 语法/属性（例如 `ctfe` 标记、编译期
   可求值函数声明、宏参数），引入依赖图、循环检测、缓存失效与跨模块编译期执行；
   明确区分“编译期错误”与“回退运行时”，并给编译期函数标注纯性/资源预算。
3. **统一 selfhost / 序列化**：把 `v3/selfhost` 的 AST/SSA/IR 与 `v3/ctfe` 的纯值
   模型对接，复用 `v3/serializer` 的 JSON/IR 序列化作为缓存/常量/宏展开协议；让
   CTFE 直接在 SSA/IR 层对纯子图求值并产出常量，而不是只接收源码字符串；同时可给
   selfhost VM 增加可插拔编译期求值阶段。
4. **安全与资源硬化**：对不可信生产输入，在进程/容器级隔离外再增加 C 层指令步数/
   内存/时间硬中断（包括长 C 库调用内部检查）、确定性分配计量、禁止宿主 string
   元表临时修改（例如为 guest 提供独立 string 值/环境）、静态效应/类型检查与
   sandbox escape/fuzz 测试。
5. **自托管 CTFE**：先由本模块作为 host 参考实现生成差分语料，逐步把求值器/序列化
   器改写为 `v3/selfhost` 可执行 IR，实现 bootstrap 自求值；在此之前本原型
   **不是**完整自托管 CTFE 或 #1092 最终交付。

## 8. 验证与当前结果

当前 CTFE 已合并进 `v3-integ` base `97bd03b`（纯 Lua 模块/测试，无 C 源码修改）；
从仓库 checkout 根目录使用已构建的 `./src/luajit` 运行（无重建要求）：

```sh
./src/luajit test/v3/ctfe_core.lua
./src/luajit -joff test/v3/ctfe_core.lua
./src/luajit test/v3/ctfe_memory.lua
./src/luajit -joff test/v3/ctfe_memory.lua
```

结果（分支报告，本次 docs pass 未重跑）：

- `test/v3/ctfe_core.lua`：默认 JIT 与 `-joff` 均输出 `ctfe_core OK`，退出码 0，
  单次进程约 0.1–0.2s。
- `test/v3/ctfe_memory.lua`：报告 112 passed, 0 failed（默认与 `-joff`），覆盖
  guest `max_mem`/`max_output` 限制、确定性序列化预算、分配器限额设置/恢复、
  guest pcall 不可吞掉 limit 错误与错误清理。
- 覆盖：算术/位运算/v3 语法、字符串/表/base/math/table、控制流/闭包/递归/多返回/
  普通与命名 vararg、全部拒绝项与 `is_pure`、steps/time/depth/memory/string/output/
  source/values 超限及 guest pcall 不可吞掉、宿主 hook/string 元表/allocator limit
  清理、普通错误传播/pcall/xpcall/error 对象、NaN/±inf/-0/整数边界与宿主逐项比对、
  序列化 roundtrip、fold、确定性、对象/模块缓存克隆隔离、`evalfile` 只读示例与
  大小限制。
- CLI 默认/`-joff`：`-e`、`--fold`、`--json`、`-f`、错误退出码均按预期。

## 9. 原型限制 / 整合注意

- 不是完整 #1092 CTFE：仅独立实验模块/CLI，未接入编译器的常量池/IR/JIT，未实现宏
  语法、跨模块依赖、持久化缓存、效应/类型系统。
- 安全边界是进程内协作式沙箱，依赖 LuaJIT 的 debug hook/string 元表/allocator 临时
  状态；不能防御宿主 C parser/VM/GC 自身缺陷，也不隔离内存/CPU/文件系统。
- 指令/内存/递归限制存在明确量化/近似与上面列出的 tail-call/命名 vararg/长 C 调用
  边界；生产级不可信源码需要 OS 级隔离与 C 层强制中断。
- 只支持 x64 LuaJIT 宿主已验证；v3 位运算/`//`/命名 vararg 依赖宿主 v3 解析器，
  在旧 LuaJIT 上这些语法会作为编译错误被拒绝。
- CTFE 仍使用自带确定性 Lua literal/JSON 编码；`v3/serializer/json.lua` 与
  `v3/serializer/envelope.lua` 已提供独立 JSON/版本化信封原型，支持子集内的一致性
  测试见 `test/v3/serializer_fuzz.lua`。后续可考虑复用其编码/IR 协议，但不属于
  当前 CTFE 原型或 C 引擎接入范围。
- 已集成于 `v3-integ`（base `97bd03b`）；修改 CTFE 模块后运行 `ctfe_core.lua` 与
  `ctfe_memory.lua` 即可，不需要改 Makefile 或重编 C。
