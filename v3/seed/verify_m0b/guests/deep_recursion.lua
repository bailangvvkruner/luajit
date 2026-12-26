-- Independent M0b guest: unbounded non-tail recursion depth for call-frame
-- limit tests. Top-level uses a non-tail result expression so there is no
-- TAILCALL at the entry frame. Only integer n expected (negative returns 0).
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
  local res = down(n, 0)
  return res + 0
end
