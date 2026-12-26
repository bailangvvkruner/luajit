-- Guest differential test P1-1: proper tail calls and host reentry budget.
local function stackerr(e)
  return type(e) == "string" and
    string.find(tostring(e), "stack overflow", 1, true) ~= nil
end
local function noleak(e)
  if type(e) ~= "string" then return false end
  local s = tostring(e)
  return string.find(s, "vm.lua", 1, true) == nil and
    string.find(s, "lib.lua", 1, true) == nil
end

-- Proper tail recursion: 50k and 100k iterations must not grow frames.
local function tail_count(n)
  if n == 0 then return 123 end
  return tail_count(n - 1)
end
local ok50, v50 = xpcall(function() return tail_count(50000) end,
  function(e) return tostring(e) end)
local ok100, v100 = xpcall(function() return tail_count(100000) end,
  function(e) return tostring(e) end)
print("tail-rec-50k", ok50, v50)
print("tail-rec-100k", ok100, v100)

-- Mutual tail recursion.
local is_even, is_odd
is_even = function(n)
  if n == 0 then return true end
  return is_odd(n - 1)
end
is_odd = function(n)
  if n == 0 then return false end
  return is_even(n - 1)
end
local okm, vm1, vm2 = xpcall(function()
  return is_even(15000), is_odd(999)
end, function(e) return tostring(e) end)
print("tail-mutual", okm, vm1, vm2)

-- Multi-return/vararg tail calls preserve all returns, including nils.
local function multi3() return 11, 22, 33 end
local function pass_vararg(...) return ... end
local function tail_multi() return multi3() end
local function tail_fwd(...) return pass_vararg(...) end
local function tail_unpack() return unpack({ 10, 20, 30 }) end
local function tail_hoststr() return string.sub("abcdef", 2, 4) end
local function paren_multi() return (multi3()) end
local function combo_ret() return nil, 7, multi3() end
local function empty_ret() return end
local function nil_ret() return nil end
print("tail-multi", select("#", tail_multi()), tail_multi())
print("tail-fwd", select("#", tail_fwd(1, nil, 3, nil, 5)), tail_fwd("a", nil, "c"))
print("tail-hostmulti", select("#", tail_unpack()), tail_unpack())
print("tail-hoststr", tail_hoststr())
print("paren-trunc", select("#", paren_multi()), paren_multi())
print("returns-misc", select("#", empty_ret()), select("#", nil_ret()),
      nil_ret(), select("#", combo_ret()), combo_ret())

-- Tail method calls preserve self and support deep recursion.
local Obj = {}
Obj.__index = Obj
function Obj:walk(n)
  if n == 0 then return self.tag end
  return self:walk(n - 1)
end
function Obj:multi(x)
  return self.tag, x, self.tag == "OBJ"
end
local obj = setmetatable({ tag = "OBJ" }, Obj)
local okw, vw = xpcall(function() return obj:walk(15000) end,
  function(e) return tostring(e) end)
print("tail-method-rec", okw, vw)
print("tail-method-multi", obj:multi("q"))
local function method_paren() return (obj:multi("p")) end
print("paren-method", select("#", method_paren()), method_paren())

-- Callable table tail recursion uses TAILCALL through __call.
local tailcallable
tailcallable = setmetatable({ tag = "TC" }, {
  __call = function(self, n)
    if n == 0 then return self.tag end
    return tailcallable(n - 1)
  end,
})
local oktc, vtc = xpcall(function() return tailcallable(15000) end,
  function(e) return tostring(e) end)
print("tail-metatable-call", oktc, vtc)

-- Non-tail parenthesized recursion and deep non-tail recursion overflow.
local function paren_rec(n)
  if n == 0 then return 0 end
  return (paren_rec(n - 1))
end
local function deep_rec(n)
  if n == 0 then return 0 end
  return 1 + deep_rec(n - 1)
end
local okpr, errpr = pcall(paren_rec, 50000)
print("paren-nontail-overflow", okpr, stackerr(errpr), noleak(errpr))
local okdr, errdr = pcall(deep_rec, 50000)
print("nontail-overflow", okdr, stackerr(errdr), noleak(errdr))
print("recover-nontail", deep_rec(15), tail_count(10))

-- Runtime error location through a tail call points at the callee line.
local function tail_boom()
  local t = nil
  return t.x
end
local function tail_caller()
  return tail_boom()
end
local oktb, errtb = pcall(tail_caller)
local tbl = tonumber(string.match(tostring(errtb), ":(%d+):"))
print("tail-error-loc", oktb, tbl ~= nil,
      string.find(tostring(errtb), "attempt to index", 1, true) ~= nil,
      noleak(errtb), tbl)

-- Deep host reentry paths: nested pcall recursion.
local function pcall_deep(n)
  if n == 0 then return 0 end
  local ok, v = pcall(pcall_deep, n - 1)
  if not ok then error(v, 0) end
  return v + 1
end
local okpd, errpd = pcall(function() return pcall_deep(50000) end)
print("reentry-pcall", okpd, stackerr(errpd), noleak(errpd))
print("reentry-pcall-recover", pcall(function() return tail_count(1000) end))

-- Self-referential __index function recursion.
local idxt = setmetatable({}, {})
getmetatable(idxt).__index = function(self, k) return self[k] end
local okix, errix = pcall(function() return idxt.missing end)
print("reentry-index", okix, stackerr(errix), noleak(errix))
idxt.present = 42
print("reentry-index-recover", idxt.present)

-- Self-referential __call recursion via pcall (host reentry per level).
local callrec
callrec = setmetatable({}, {
  __call = function(self, n)
    if n <= 0 then return 0 end
    local ok, v = pcall(callrec, n - 1)
    if not ok then error(v, 0) end
    return v + 1
  end,
})
local okcc, errcc = pcall(function() return callrec(50000) end)
print("reentry-call", okcc, stackerr(errcc), noleak(errcc))

-- Recursive arithmetic and __tostring metamethod dispatch.
local addmt = {}
local addobj = setmetatable({}, addmt)
addmt.__add = function(a, b) return addobj + 1 end
local okadd, erradd = pcall(function() return addobj + 1 end)
print("reentry-add", okadd, stackerr(erradd), noleak(erradd))
local tstr = setmetatable({}, {
  __tostring = function(self)
    local s = tostring(self)
    return s
  end,
})
local okts, errts = pcall(function() return tostring(tstr) end)
print("reentry-tostring", okts, stackerr(errts), noleak(errts))

-- Sort comparator recursion.
local sortarr = { 3, 1, 2 }
local function badcomp(a, b)
  table.sort(sortarr, badcomp)
  return a < b
end
local oksort, errsort = pcall(function() table.sort(sortarr, badcomp) end)
print("reentry-sort", oksort, stackerr(errsort), noleak(errsort))
local arr2 = { 3, 1, 2 }
table.sort(arr2)
print("reentry-sort-recover", arr2[1], arr2[2], arr2[3])

-- gsub callback recursion: host succeeds at depth 500; VM budget must catch
-- cleanly before host stack exhaustion, and either outcome is normalized.
local function gsub_deep(d)
  if d <= 0 then return "x" end
  return (string.gsub("a", ".", function() return gsub_deep(d - 1) end))
end
local okg, rg = pcall(gsub_deep, 200)
local goodg = (okg and rg == "x") or
  (not okg and stackerr(rg))
print("reentry-gsub", goodg,
      (not okg) and (not noleak(rg)) or false)
print("reentry-gsub-recover",
      string.gsub("abc", ".", function(c)
        if c == "b" then return "B" end
        return c
      end))

print("recover-final", tail_count(100), pcall(function() return 6 * 7 end))
