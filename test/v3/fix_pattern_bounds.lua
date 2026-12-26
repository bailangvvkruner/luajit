-- Pattern bounds/lifecycle tests: frame expansion, long heap programs,
-- multi-match gsub/gmatch cleanup and error recovery (F-08/F-09).
-- Run with default JIT and -joff.
local passed, failed = 0, 0
local function check(name, cond, detail)
  if cond then passed = passed + 1
  else
    failed = failed + 1
    io.stderr:write("FAIL: "..name..(detail and (" -- "..detail) or "").."\n")
  end
end
local function eq(name, got, exp)
  check(name, got == exp, "got "..tostring(got)..", expected "..tostring(exp))
end

-- F-09: patterns needing > PAT_FRAMES_INLINE (64) frames allocate heap frames
-- and free them on both success and failure paths.
do
  local p = string.rep("a?", 70).."%d"
  local s = string.rep("a", 70)
  for _ = 1, 10 do
    local ok, r = pcall(string.find, s, p)
    check("F09 heap frames failure pcall", ok, tostring(r))
    eq("F09 heap frames failure nil", r, nil)
  end
  -- Same deep optional chain but with a matching suffix succeeds.
  local p2 = string.rep("a?", 70).."7"
  local ok, a, b = pcall(string.find, s.."7", p2)
  check("F09 heap frames success pcall", ok, tostring(a).." "..tostring(b))
  check("F09 heap frames success", a == 1 and b == 71, tostring(a).." "..tostring(b))
  -- Repeated memo allocation/cleanup with frames heap under GC pressure.
  collectgarbage("collect")
  local ok3, r3 = pcall(string.find, string.rep("a", 200), string.rep("a?", 70).."%d")
  check("F09 frames under GC", ok3 and r3 == nil, tostring(r3))
end

-- Long patterns (> PAT_TOKMAX) take the heap program path; exercise repeated
-- gsub/gmatch calls, set overflow threshold, and callback error cleanup.
do
  local lit = string.rep("a", 250)
  local pat = lit.."b"          -- 251 literal tokens, no bracket sets
  local src = string.rep(lit.."b", 20)
  eq("long pattern match", string.match(src, "^"..pat), lit.."b")
  local out, n = string.gsub(src, pat, "X")
  eq("long pattern gsub n", n, 20)
  eq("long pattern gsub out", out, string.rep("X", 20))
  local gc = 0
  for v in string.gmatch(src, pat) do
    gc = gc + 1
    eq("long pattern gmatch value", v, lit.."b")
  end
  eq("long pattern gmatch count", gc, 20)

  -- Many bracket sets (> PAT_SETMAX) also use the heap program path.
  local setpat = string.rep("[ab]", 40).."c"
  local setsrc = string.rep("ab", 20).."c"
  eq("set heavy match", string.match(setsrc, setpat), setsrc)
  eq("set heavy gsub", select(2, string.gsub(setsrc, setpat, "Z")), 1)
  local sc = 0
  for _ in string.gmatch(setsrc..setsrc, setpat) do sc = sc + 1 end
  eq("set heavy gmatch", sc, 2)

  -- Callback raises after several heap-program substitutions; state must be
  -- released and later pattern calls must still work.
  local calls = 0
  local ok, err = pcall(function()
    return string.gsub(src, pat, function(x)
      calls = calls + 1
      if calls == 3 then error("boom") end
      return "Y"
    end)
  end)
  check("long gsub callback error caught", not ok and tostring(err):find("boom", 1, true) ~= nil)
  local out2, n2 = string.gsub(src, pat, "Q")
  eq("long gsub after callback error out", out2, string.rep("Q", 20))
  eq("long gsub after callback error n", n2, 20)
  local gm2 = 0
  for v in string.gmatch(src, pat) do gm2 = gm2 + 1 end
  eq("long gmatch after callback error", gm2, 20)
end

-- Long pattern with nested captures / quantifiers and gsub reentrancy.
do
  local pat = string.rep("(a?)", 30).."b"
  local src = string.rep(string.rep("a", 30).."b", 5)
  local n = 0
  local out, cnt = string.gsub(src, pat, function()
    n = n + 1
    -- Reentrant pattern use while gsub callback is active.
    assert(string.find("xy", "(x)"))
    return "Z"
  end)
  eq("nested long gsub n", cnt, 5)
  eq("nested long gsub callback n", n, 5)
  eq("nested long gsub out", out, "ZZZZZ")
end

-- Invalid/truncated patterns still error cleanly after long pattern work.
do
  local bad = string.rep("a", 300).."["
  local ok, err = pcall(string.find, string.rep("a", 300), bad)
  check("long malformed pattern error", not ok and
        tostring(err):find("malformed pattern", 1, true) ~= nil, tostring(err))
  local ok2 = pcall(string.gsub, "abc", ")", "X")
  check("gsub malformed capture error", not ok2)
end

print(string.format("fix_pattern_bounds: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
