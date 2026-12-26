-- Pattern backreference budget fix (F-07) and multi-match cumulative budget (F-08).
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
local function expect_complex(fn, name)
  local ok, err = pcall(fn)
  check(name, not ok and type(err) == "string" and
        err:find("pattern too complex", 1, true) ~= nil,
        "ok="..tostring(ok).." err="..tostring(err))
end

-- Classic backreference semantics remain intact.
do
  local a, b, caps = string.find("abcabc", "(abc)%1")
  eq("classic find a", a, 1)
  eq("classic find b", b, 6)
  eq("classic find capture", caps, "abc")
  eq("classic match", string.match("abab", "(ab)%1"), "ab")
  eq("classic match mismatch", string.match("abac", "(ab)%1"), nil)
  eq("classic backref empty", string.match("b", "(a*)%1"), "")
  local out, n = string.gsub("abab abab", "(ab)%1", "X")
  eq("classic gsub out", out, "X X")
  eq("classic gsub n", n, 2)
  local gm = {}
  for x in string.gmatch("abab abab", "(ab)%1") do gm[#gm+1] = x end
  eq("classic gmatch count", #gm, 2)
  eq("classic gmatch cap", gm[1], "ab")
end

-- F-07: legal long-text patterns that never reach/compare a backref must not
-- be misreported as "pattern too complex" just because scans accumulate.
do
  local s = string.rep("a", 5000).."b"
  local t0 = os.clock()
  local ok, r1, r2 = pcall(string.find, s, "a*(b)c%1")
  check("F07 a*(b)c%1 pcall", ok, tostring(r1).." "..tostring(r2))
  eq("F07 a*(b)c%1 nil", r1, nil)
  ok, r1, r2 = pcall(string.find, s, "a*(b)%1")
  check("F07 a*(b)%1 pcall", ok, tostring(r1).." "..tostring(r2))
  eq("F07 a*(b)%1 nil", r1, nil)
  ok, r1, r2 = pcall(string.find, s, "^a*(b)c%1")
  check("F07 anchored pcall", ok, tostring(r1).." "..tostring(r2))
  eq("F07 anchored nil", r1, nil)
  local okm, mv = pcall(string.match, s, "a*(b)c%1")
  check("F07 match pcall", okm, tostring(mv))
  eq("F07 match nil", mv, nil)
  local okg, gv, gn = pcall(string.gsub, s, "a*(b)c%1", "X")
  check("F07 gsub pcall", okg, tostring(gv))
  eq("F07 gsub out", gv, s)
  eq("F07 gsub count", gn, 0)
  local okgm, gm = pcall(function()
    local f = string.gmatch(s, "a*(b)c%1")
    return f()
  end)
  check("F07 gmatch pcall", okgm, tostring(gm))
  eq("F07 gmatch nil", gm, nil)
  local dt = os.clock() - t0
  check("F07 time bound", dt < 5.0, string.format("dt=%.3fs", dt))
end

-- F-07: actual backref byte comparisons are still budgeted; repeated large
-- successful comparisons followed by a failing suffix must error clearly.
do
  local src = string.rep("a", 5000).."b"..string.rep("a", 5000).."d"
  local t0 = os.clock()
  expect_complex(function()
    return string.find(src, "(%a+)b%1c")
  end, "F07 real backref compare budget")
  check("F07 compare budget fast", os.clock() - t0 < 3.0)
  -- Anchored single-candidate version only compares once and returns nil.
  local ok, r = pcall(string.find, src, "^(%a+)b%1c")
  check("F07 anchored compare pcall", ok, tostring(r))
  eq("F07 anchored compare nil", r, nil)
end

-- F-08: gsub/gmatch accumulate work across multiple replacement attempts /
-- iterator calls and stop with the standard complexity error instead of
-- running unboundedly. 6000 is above the per-candidate scan cost but below
-- the per-attempt fast limit, so this exercises the cumulative budget.
do
  local s = string.rep("a", 80).."b"
  local t0 = os.clock()
  expect_complex(function()
    return string.gsub(s, "a*a*a*a*(b)c%1", "X")
  end, "F08 gsub backtracking budget")
  check("F08 gsub budget fast", os.clock() - t0 < 3.0)
  local s2 = string.rep("a", 6000).."b"
  t0 = os.clock()
  expect_complex(function()
    return string.gsub(s2, "a*(b)c%1", "X")
  end, "F08 gsub cumulative simple budget")
  check("F08 gsub cumulative fast", os.clock() - t0 < 3.0)
  local gm_iter
  expect_complex(function()
    gm_iter = string.gmatch(s2, "a*(b)c%1")
    return gm_iter()
  end, "F08 gmatch cumulative simple budget")
  -- Budget exhaustion is retained across pcall: retrying the iterator still
  -- reports the error rather than restarting from scratch silently.
  expect_complex(function() return gm_iter() end,
                 "F08 gmatch exhausted after pcall")
  -- Failure cleanup: a fresh pattern call still works after the pcall error.
  local out, n = string.gsub("abcabc", "b", "X")
  eq("F08 post-error gsub out", out, "aXcaXc")
  eq("F08 post-error gsub n", n, 2)
end

-- F-08: normal multi-match gmatch/gsub over many iterations remains exact.
do
  local src = string.rep("ab", 1000)
  local count = 0
  for a, b in string.gmatch(src, "(%a)(%a)") do
    if a == "a" and b == "b" then count = count + 1 end
  end
  eq("F08 gmatch 1000 matches", count, 1000)
  local out, n = string.gsub(src, "ab", "ba")
  eq("F08 gsub 1000 matches n", n, 1000)
  eq("F08 gsub 1000 matches out", out, string.rep("ba", 1000))
  -- gmatch with a backref pattern over many blocks still matches all blocks.
  local blocks = string.rep(string.rep("a", 8).."b"..string.rep("a", 8).."c", 50)
  local mc = 0
  for cap in string.gmatch(blocks, "(a+)b%1c") do
    mc = mc + 1
    if #cap ~= 8 then mc = -1000 end
  end
  eq("F08 gmatch backref blocks", mc, 50)
end

print(string.format("fix_pattern_backref: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
