-- Independent M0c verifier guest: PHI loops with parallel-copy swap cycles,
-- nested branches/merges, negative modulo, division, unary and boolean ops.
return function(n)
  local a = 1
  local b = 2
  local c = 3
  local i = 1
  local acc = 0
  while i <= n do
    local t1 = a
    local t2 = b
    local t3 = c
    a = t3 + i % 7
    b = t1 * 2 - i / 4
    c = t2 + 1
    local q = (i * 3 - 5) % -4
    if q > 0 then
      acc = acc + a + q
    elseif q == 0 then
      acc = acc - b
    else
      acc = acc + c - q
    end
    if i % 3 == 0 then
      local x = a
      a = b
      b = x
    end
    if not (b > c) then
      acc = acc + 1
    else
      acc = acc + -a
    end
    i = i + 1
  end
  return acc
end
