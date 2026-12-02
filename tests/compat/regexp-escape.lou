const xs = ["abc", "a-b", "foo.bar", "a/b", "a b", "\n", "1a", "é", "$", "[a]", "\\", "a,b", "\t", "\u2028", "(x)", "^$*+?{}|", "!", "_", "😀", "\u00a0", "\u3000"];
for (const x of xs) console.log(JSON.stringify(x), "=>", JSON.stringify(RegExp.escape(x)));
try { RegExp.escape(123); } catch (e) { console.log(e.name); }
