-- Independent M0c verifier guest: bounded non-tail recursion for the exact
-- 256-frame boundary test.  Entry frame + down(n..0) gives max depth n+2.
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
