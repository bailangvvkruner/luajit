-- Independent M0b guest: top-level entry returns varying scalar counts
-- (0, 2, 3 and 4 values including nil/boolean/string/number) to exercise the
-- documented CLI tab-separated Lua-print-compatible multi-return contract.
return function(n)
  if n < 0 then
    return
  end
  if n == 0 then
    return "z", true
  end
  if n == 1 then
    return nil, false, "x"
  end
  return n, n + 1, nil, "q"
end
