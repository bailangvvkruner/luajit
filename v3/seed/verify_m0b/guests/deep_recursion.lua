-- Independent M0b guest: unbounded non-tail recursion depth for call-frame
-- limit tests. Only integer n expected (negative returns 0).
return function(n)
  local function down(k, acc)
    if k <= 0 then
      return acc
    end
    local r = down(k - 1, acc + k)
    return r + 1
  end
  if n < 0 then
    return 0
  end
  return down(n, 0)
end
