# v3/ctfe/ — Compile-Time Evaluation prototype (#1092)

Experimental, pure-Lua CTFE sandbox for the LuaJIT v3 branch.  It is **not** a
full compiler/macro system; see [`v3/docs/CTFE_PROTOTYPE.md`](../docs/CTFE_PROTOTYPE.md)
for the complete design, supported subset, rejection list, resource model and
integration path.

## Quick start

```sh
# CLI: expression / chunk
luajit v3/ctfe/ctfe.lua -e '1 + 2 * 3'                    # -> 7
luajit v3/ctfe/ctfe.lua -e 'local s=0; for i=1,10 do s=s+i end; return s'  # -> 55
luajit v3/ctfe/ctfe.lua --fold 'string.rep("ab", 3)'      # -> "ababab"
luajit v3/ctfe/ctfe.lua -f v3/ctfe/examples/pure_chunk.lua
luajit v3/ctfe/ctfe.lua --json -e 'return {10, 20, 30}'   # -> [10,20,30]
```

```lua
local ctfe = dofile("v3/ctfe/ctfe.lua")   -- or require("v3.ctfe.ctfe")

-- Expression or chunk; errors (including resource limits) are catchable.
local v = ctfe.eval("(7 // 2) + (5 & 3) + (1 << 4)")
assert(v == 24)

-- Multiple return values / varargs (including v3 named vararg).
local p = ctfe.eval_pack([[
  local function f(a, ...va) return a + va.n + (va[1] or 0) end
  return f(10, 20, 30)
]])
assert(p.n == 1 and p[1] == 32)

-- Sandbox rejects side effects and host access.
local ok, err = pcall(ctfe.eval, "io.open('/tmp/x', 'w')")
assert(not ok and tostring(err):find("io", 1, true))
assert(ctfe.is_pure("1 + 2") == true)
assert(ctfe.is_pure("os.time()") == false)

-- Compile-time constant folding to a deterministic Lua literal.
assert(ctfe.fold("1 + 2 * 3") == "7")
assert(ctfe.serialize({ b = 2, a = 1 }) == ctfe.serialize({ a = 1, b = 2 }))

-- Cache / determinism example (tables are deep-cloned on cache hits).
local ev = ctfe.new({ cache = true })
local r1 = ev.eval("return {1, 2}")
local r2 = ev.eval("return {1, 2}")
assert(r1[1] == 1 and r2[1] == 1 and r1 ~= r2)
assert(ev.stats.hits == 1 and ev.stats.misses == 1)

-- Resource limits: over-limit calls raise catchable ctfe: limit exceeded: ...
local lok, lerr = pcall(ctfe.eval, "while true do end",
                        { max_steps = 1000 })
assert(not lok and tostring(lerr):find("step limit", 1, true))

-- Read-only source file evaluation.
local t, msg, q, bits = ctfe.evalfile("v3/ctfe/examples/pure_chunk.lua")
assert(t.fib10 == 55 and msg == "fib(10)=55" and q == 3 and bits == 1)
```

## API summary

| Function | Meaning |
|---|---|
| `ctfe.eval(source, opts)` | Evaluate expression/chunk, return all values; raises catchable error. |
| `ctfe.eval_pack(source, opts)` | Same, returning `{ n = ..., [1..n] = values }` (preserves nil/no-result). |
| `ctfe.evalfile(path, opts)` | Read-only source file load (capped by `max_source`) then `eval`. |
| `ctfe.is_pure(source, opts)` | `true` if sandbox evaluation succeeds and result is serializable; else `false, reason`. |
| `ctfe.fold(source, opts)` | Evaluate a single-value pure expression/chunk to a deterministic Lua literal string. |
| `ctfe.serialize(value, opts)` | Deterministic Lua-literal encoding of scalar/acyclic table values. |
| `ctfe.to_json(value, opts)` | Deterministic JSON encoder (independent of the serializer branch; empty tables encode as `[]`, numbers use `%.17g`). |
| `ctfe.dump(...)` | Tab-joined serialized arguments. |
| `ctfe.new(defaults)` | Evaluator object with its own default options, cache and `stats`. |
| `ctfe.clear_cache()` | Clear the optional module-level cache used by `opts.cache = true`. |

The CTFE JSON/Lua-literal encoders are not replaced by `v3.serializer`: consistency
with `v3.serializer.json` and the versioned `v3.serializer.envelope` v1 wrapper
is checked for the supported subset by `test/v3/serializer_fuzz.lua` (see
[`v3/docs/SERIALIZER_ENVELOPE.md`](../docs/SERIALIZER_ENVELOPE.md)). Unsupported
features and encoding differences (empty table `[]` vs `{}`, `%.17g` numbers)
remain intentionally separate prototype behavior.

Default limits: `max_steps=200000`, `max_time=1.0` CPU s, `max_depth=64`,
`max_mem=1 MiB`, `max_string=65536`, `max_output=65536`,
`max_source=262144`, `max_values=128`.  All are configurable per call or on a
`ctfe.new` object; invalid values raise a `ctfe:` argument error.  Resource
errors are prefixed `ctfe: limit exceeded:` and cannot be caught by guest
`pcall`/`xpcall` (host `pcall` catches them normally).  Serialization/JSON
paths account deterministic escaped/quoted lengths against `max_output` before
building strings; `test/v3/ctfe_memory.lua` covers the memory/output budgets
and allocator-limit cleanup (reported 112 checks, default and `-joff`).

`opts.mode` is `"auto"` (default: try expression first, then chunk), `"expr"`
or `"chunk"`.  `opts.name` sets the chunk source name (default `"=ctfe"`).
`opts.cache = true` uses the module cache; a table can be passed as an explicit
cache; `ctfe.new()` enables its own cache by default.

The implementation intentionally accepts v3 host syntax inside guest source
(`//`, bitwise operators/compound assignment, `const`, short functions, named
varargs) because the host parser compiles the source; the module itself stays
Lua 5.1-compatible.
