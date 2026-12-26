-- Pattern engine memory accounting tests.
-- Run with default JIT and -joff:
--   luajit test/v3/pattern_memory.lua
--   luajit -joff test/v3/pattern_memory.lua

local passed, failed = 0, 0
local function check(name, cond, detail)
  if cond then
    passed = passed + 1
  else
    failed = failed + 1
    io.stderr:write("FAIL: " .. name .. (detail and (" -- " .. tostring(detail)) or "") .. "\n")
  end
end

local function allocated()
  local v = collectgarbage("allocated")
  assert(type(v) == "number")
  return v
end

local function full_collect()
  collectgarbage("collect")
  collectgarbage("collect")
end

local function mem_delta_after(fn, max_delta)
  full_collect()
  local before = allocated()
  fn()
  full_collect()
  local after = allocated()
  return after - before, before, after
end

local function has_not_enough_memory(err)
  return type(err) == "string" and err:find("not enough memory", 1, true) ~= nil
end

local saved_limit = collectgarbage("getallocatorlimit")
collectgarbage("setallocatorlimit", 0)

-- A pattern longer than PAT_TOKMAX/PAT_KEYMAX always takes the heap program
-- path. Its allocations must be visible to the allocator limit and released
-- by both normal and error paths.
do
  local lit = string.rep("a", 600)
  local longpat = string.rep("%a", 600) .. "b"
  local longsrc = lit .. "b"

  local a, b = string.find(longsrc, longpat)
  check("long heap pattern baseline match", a == 1 and b == 601,
        tostring(a) .. " " .. tostring(b))

  -- Warm the C call/stack path so the limit failure below is the pattern's
  -- heap program allocation, not stack growth.
  pcall(string.find, "x", "y")
  full_collect()
  local base = allocated()
  collectgarbage("setallocatorlimit", base + 512)
  local m0 = nil
  local ok, err = pcall(string.find, longsrc, longpat)
  collectgarbage("setallocatorlimit", 0)
  local m1 = collectgarbage("meminfo")
  check("long heap pattern OOM caught", not ok and has_not_enough_memory(err),
        tostring(err))
  check("long heap pattern OOM visited allocator limit",
        type(m1) == "table" and m1.limit_hits > 0, m1 and m1.limit_hits)

  -- With enough headroom the exact same call succeeds under a finite limit.
  full_collect()
  base = allocated()
  collectgarbage("setallocatorlimit", base + 65536)
  local ok2, a2, b2 = pcall(string.find, longsrc, longpat)
  collectgarbage("setallocatorlimit", 0)
  check("long heap pattern finite limit success",
        ok2 == true and a2 == 1 and b2 == 601,
        tostring(ok2) .. " " .. tostring(a2) .. " " .. tostring(b2))

  -- Repeated limit failures must release partial programs.
  local delta = mem_delta_after(function()
    for _ = 1, 4 do
      full_collect()
      local cur = allocated()
      collectgarbage("setallocatorlimit", cur + 512)
      local okc, errc = pcall(string.find, longsrc, longpat)
      collectgarbage("setallocatorlimit", 0)
      check("heap pattern repeated OOM", not okc and has_not_enough_memory(errc),
            tostring(errc))
    end
  end, 2048)
  check("heap pattern OOM no leak", delta <= 2048, tostring(delta))

  -- Runtime error from a heap program (malformed token) unwinds via longjmp.
  local badpat = string.rep("%a", 600) .. "["
  local err_count = 0
  local delta2 = mem_delta_after(function()
    for _ = 1, 4 do
      local okb, errb = pcall(string.find, longsrc, badpat)
      check("long malformed pattern raises", not okb and
            tostring(errb):find("malformed pattern", 1, true) ~= nil,
            tostring(errb))
      err_count = err_count + 1
    end
  end, 2048)
  check("long malformed pattern checked", err_count == 4)
  check("long malformed pattern error no leak", delta2 <= 2048, tostring(delta2))

  -- Invalid capture replacement in gsub after heap-program matching.
  local src20 = string.rep(longsrc, 20)
  local delta3 = mem_delta_after(function()
    for _ = 1, 4 do
      local okr, errr = pcall(string.gsub, src20, longpat, "%2")
      check("long gsub replacement error", not okr and
            tostring(errr):find("invalid capture index", 1, true) ~= nil,
            tostring(errr))
    end
  end, 2048)
  check("long gsub replacement error no leak", delta3 <= 2048, tostring(delta3))

  -- Callback error after several matches on a heap program.
  local calls = 0
  local okcb, errcb = pcall(function()
    return string.gsub(src20, longpat, function()
      calls = calls + 1
      if calls == 3 then error("callback boom") end
      return "Y"
    end)
  end)
  check("long gsub callback error caught",
        not okcb and tostring(errcb):find("callback boom", 1, true) ~= nil,
        tostring(errcb))
  local out, n = string.gsub(src20, longpat, "Q")
  check("long gsub after callback error", out == string.rep("Q", 20) and n == 20,
        tostring(out) .. " " .. tostring(n))

  -- Reentrant callback with another long heap pattern must preserve results
  -- and cleanup for both outer and inner states.
  local pat_a = string.rep("%a", 300) .. "y"
  local pat_b = string.rep("%a", 300) .. "q"
  local inner_n = 0
  local outer = string.rep(string.rep("a", 300) .. "y", 3)
  local outr, nr = string.gsub(outer, pat_a, function()
    local ia, ib = string.find(string.rep("a", 300) .. "q", pat_b)
    if ia then inner_n = inner_n + 1 end
    check("reentrant inner long match", ia == 1 and ib == 301,
          tostring(ia) .. " " .. tostring(ib))
    return "Z"
  end)
  check("reentrant outer gsub", outr == "ZZZ" and nr == 3,
        tostring(outr) .. " " .. tostring(nr))
  check("reentrant inner count", inner_n == 3, tostring(inner_n))

  -- Normal repeated gsub/gmatch cycles release memo and program state.
  local delta4 = mem_delta_after(function()
    for _ = 1, 10 do
      local o, c = string.gsub(src20, longpat, "W")
      check("cycle long gsub", o == string.rep("W", 20) and c == 20,
            tostring(o) .. " " .. tostring(c))
    end
  end, 2048)
  check("long gsub cycle no leak", delta4 <= 2048, tostring(delta4))
end

-- Memoization arrays (runlen/dsu/runbuilt/dsubuilt/memobits) use tracked
-- allocations and clean up if one allocation fails mid-setup.
do
  local pat = "^" .. string.rep("a?", 12) .. "%d"
  local src = string.rep("a", 2000)
  check("memo baseline no match", string.find(src, pat) == nil)

  full_collect()
  local hits0 = collectgarbage("meminfo").limit_hits
  full_collect()

  local memo_err_count = 0
  local delta = mem_delta_after(function()
    for _ = 1, 8 do
      full_collect()
      local cur = allocated()
      collectgarbage("setallocatorlimit", cur + 512)
      local ok, err = pcall(string.find, src, pat)
      collectgarbage("setallocatorlimit", 0)
      check("memo OOM caught", not ok and has_not_enough_memory(err),
            tostring(err))
      if not ok then memo_err_count = memo_err_count + 1 end
    end
  end, 2048)
  local hits1 = collectgarbage("meminfo").limit_hits
  check("memo OOM count", memo_err_count == 8, tostring(memo_err_count))
  check("memo OOM visited allocator limit", hits1 > hits0,
        tostring(hits0) .. " -> " .. tostring(hits1))
  check("memo OOM no leak", delta <= 2048, tostring(delta))

  -- Repeated successful memo allocation/free remains balanced.
  local delta2 = mem_delta_after(function()
    for _ = 1, 20 do
      check("memo cycle no match", string.find(src, pat) == nil)
    end
  end, 2048)
  check("memo cycle no leak", delta2 <= 2048, tostring(delta2))
end

-- Heap frame arrays (iterative matcher beyond PAT_FRAMES_INLINE) are tracked
-- and released when allocation fails after memo arrays have been set up.
do
  local pat = string.rep("a?", 70) .. "%d"
  local src = string.rep("a", 70)
  check("frames baseline no match", string.find(src, pat) == nil)

  full_collect()
  local delta = mem_delta_after(function()
    for _ = 1, 4 do
      full_collect()
      local cur = allocated()
      -- Memo arrays (~1.9KB) fit; the 72-frame heap array (~2.8KB) does not.
      collectgarbage("setallocatorlimit", cur + 3000)
      local ok, err = pcall(string.find, src, pat)
      collectgarbage("setallocatorlimit", 0)
      check("frames OOM caught", not ok and has_not_enough_memory(err),
            tostring(err))
    end
  end, 2048)
  check("frames OOM no leak", delta <= 2048, tostring(delta))

  -- Frames success path still works after those failures.
  local pat2 = string.rep("a?", 70) .. "7"
  local a, b = string.find(src .. "7", pat2)
  check("frames after OOM success", a == 1 and b == 71,
        tostring(a) .. " " .. tostring(b))
end

-- Pattern heap allocations must not leak through gsub when output building
-- fails under a tight allocator limit.  Release occurs before LuaL buffer
-- finalization, so restoring the limit leaves a clean heap.
do
  local pat = string.rep("%a", 200) .. "b"
  local src = string.rep("a", 200) .. "b"
  local old_pat = string.rep("%a", 150) .. "["
  full_collect()
  local delta = mem_delta_after(function()
    for _ = 1, 4 do
      full_collect()
      local cur = allocated()
      collectgarbage("setallocatorlimit", cur + 512)
      local ok, err = pcall(string.find, src, pat)
      collectgarbage("setallocatorlimit", 0)
      check("large pattern limit cleanup", not ok and has_not_enough_memory(err),
            tostring(err))
      -- Interleave a different long malformed pattern error.
      local ok2, e2 = pcall(string.find, string.rep("a", 150), old_pat)
      check("interleaved long pattern error", not ok2 and
            tostring(e2):find("malformed pattern", 1, true) ~= nil, tostring(e2))
    end
  end, 2048)
  check("output/error interleave no leak", delta <= 2048, tostring(delta))
end

collectgarbage("setallocatorlimit", saved_limit)
full_collect()

print(string.format("pattern_memory: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
