-- Independent verifier M0a guest: loop-carried PHI swap, boolean flags,
-- string length, division, nested branches.
return function(n)
  local a = 1
  local b = 2
  local i = 1
  local sum = 0
  while i <= n do
    local t = a
    a = b
    b = t
    local k = i % 2
    if k == 0 then
      sum = sum + a
    else
      sum = sum + b
    end
    if i % 5 == 0 then
      sum = sum + #"x" * i
    end
    i = i + 1
  end
  local flag = false
  if sum > 0 then
    flag = true
  end
  if not flag then
    sum = sum + 1
  end
  local x = -sum
  if x < 0 then
    sum = sum + 2
  end
  return sum / 3
end
