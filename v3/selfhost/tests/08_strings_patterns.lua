print("sub", string.sub("abcdef", 2, 4), string.sub("abcdef", -3), string.sub("abcdef", 2, -2))
print("len", string.len("hello"), #"world", string.rep("ab", 3), string.reverse("abc"))
print("case", string.upper("aBc"), string.lower("AbC"))
print("byte", string.byte("A"), string.char(65, 66, 67), string.byte("abc", 2, 3))
print("find", string.find("hello world", "world"), string.find("hello", "l+"), string.find("abc123", "%d+"))
print("findcap", string.find("key=value", "(%w+)=(%w+)"))
print("match", string.match("abc123", "(%a+)(%d+)"), string.match("foo", "%a+"))
print("plain", string.find("a.b", ".", 1, true), string.find("a.b", "%."))
print("anchor", string.find("abcabc", "^abc"), string.find("abcabc", "bc$"))
local words = {}
for w in string.gmatch("one two three", "%a+") do
  words[#words + 1] = w
end
print("gmatch", #words, words[1], words[2], words[3])
print("gsub", string.gsub("hello world", "%a+", function(w) return string.upper(w) end))
print("gsub2", string.gsub("a1b2", "(%d)", "[%1]"))
print("gsub3", string.gsub("aaa", "a", "b", 2))
local map = { cat = "meow", dog = "woof" }
print("gsubtbl", string.gsub("cat and dog", "%a+", map))
print("fmt", string.format("%d %s %.2f %x", 42, "ok", 3.14159, 255))
print("set", string.find("abc123", "[a-z]+"), string.match("abc123", "[^%d]+"), string.match("a,b,c", "[,]+"))
