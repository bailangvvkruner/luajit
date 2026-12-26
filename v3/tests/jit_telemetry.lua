-- Optional JIT fallback/abort statistics API test.
-- Passes with JIT on, with -joff (counters stay zero) and on the baseline
-- interpreter (skips if the additive jit.util.stats API is unavailable).

local has_jit, jitmod = pcall(require, "jit")
if not has_jit or type(jitmod) ~= "table" then
  print("SKIP jit_telemetry: no jit")
  return
end
local ok, util = pcall(require, "jit.util")
if not ok or type(util) ~= "table" or type(util.stats) ~= "function" then
  print("SKIP jit_telemetry: jit.util.stats not available")
  return
end
assert(type(util.statsreset) == "function", "statsreset missing")

-- Existing public jit API must remain intact.
assert(type(jit.status) == "function")
assert(type(jit.on) == "function" and type(jit.off) == "function")
assert(type(jit.flush) == "function" and type(jit.security) == "function")
assert(type(jit.attach) == "function")
assert(type(jit.version) == "string" and type(jit.version_num) == "number")
assert(type(jit.os) == "string" and type(jit.arch) == "string")
local st_on = jit.status()
assert(type(st_on) == "boolean")

util.statsreset()
local z = util.stats()
for _, k in ipairs({"started","compiled","aborted","mcode_retry",
                    "blacklisted","penalties"}) do
  assert(type(z[k]) == "number" and z[k] == 0, "reset counter " .. k)
end
assert(type(z.on) == "boolean", "on flag")
assert(type(z.abort) == "table" and type(z.nyi_bytecode) == "table")
assert(type(z.fallback_ff) == "table" and type(z.links) == "table")

-- Hot zero-upvalue closure: now recorded and compiled instead of FNEW NYI.
local function zero_loop(n)
  local s = 0
  for i = 1, n do
    local f = function(x) return x + 1 end
    s = s + f(i)
  end
  return s
end
-- Hot local-upvalue closure: still governed NYI fallback (FNEW).
local function local_loop(n)
  local t = {}
  for i = 1, n do
    t[i] = function() return i end
  end
  local s = 0
  for i = 1, n do s = s + t[i]() end
  return s
end
-- Hot recorded builtins.
local function builtin_loop(n)
  local t = {0}
  local f = 0
  local z = 0
  for i = 1, n do
    table.insert(t, 2, i)
    z = z + math.fmod(i, 3.5)
    f = f + #string.format("%s:%s", i, true)
  end
  return #t, z, f
end
assert(zero_loop(2000) == 2000 * 2003 / 2)
assert(local_loop(500) == 500 * 501 / 2)
local bt, bz, bf = builtin_loop(1500)
assert(bt == 1501 and bf > 0 and bz == bz)

local s = util.stats()
if not s.on then
  assert(s.started == 0 and s.compiled == 0 and s.aborted == 0,
         "JIT-off counters stay zero")
  print("OK jit_telemetry joff")
  return
end
assert(s.started > 0, "trace starts counted")
assert(s.compiled > 0, "trace compiles counted")
assert(s.aborted > 0, "FNEW fallback aborts counted")
assert(type(s.abort.NYIBC) == "number" and s.abort.NYIBC > 0,
       "NYIBC abort count")
assert(type(s.nyi_bytecode.FNEW) == "number" and s.nyi_bytecode.FNEW > 0,
       "FNEW NYI bytecode count")
local compiled_links = 0
for _, v in pairs(s.links) do compiled_links = compiled_links + v end
assert(compiled_links > 0, "trace link counts")
assert(s.started == s.compiled + s.aborted, "started == compiled + aborted")

-- Reset clears all counters again.
util.statsreset()
local r = util.stats()
assert(r.started == 0 and r.compiled == 0 and r.aborted == 0,
       "statsreset clears counters")
assert(next(r.abort) == nil and next(r.nyi_bytecode) == nil,
       "statsreset clears detail tables")

print("OK jit_telemetry", s.started, s.compiled, s.aborted,
      s.abort.NYIBC or 0, s.nyi_bytecode.FNEW or 0)
