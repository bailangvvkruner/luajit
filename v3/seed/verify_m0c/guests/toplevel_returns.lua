-- Independent M0c verifier guest: top-level multi-return with 0, 2, 3 and 4
-- scalar values (nil/boolean/string/number) for CLI formatting parity with
-- stock Lua print() and multi-return stats.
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
  if n == 2 then
    return 1, 2, 3, 4
  end
  return n, n + 1
end
