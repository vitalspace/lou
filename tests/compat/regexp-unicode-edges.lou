function show(label, fn) {
  try { console.log(label, JSON.stringify(fn())); }
  catch (e) { console.log(label, e.name); }
}
var re = /a/g;
show("exec1", () => { var m = re.exec("aa"); return [m && m.index, re.lastIndex]; });
show("exec2", () => { var m = re.exec("aa"); return [m && m.index, re.lastIndex]; });
show("exec3", () => { var m = re.exec("aa"); return [m, re.lastIndex]; });
re.lastIndex = 1;
show("exec4", () => { var m = re.exec("aa"); return [m && m.index, re.lastIndex]; });
var y = /a/y;
show("sticky", () => { y.lastIndex = 1; var m = y.exec("ba"); return [m && m.index, y.lastIndex]; });
show("stickyMiss", () => { y.lastIndex = 0; var m = y.exec("ba"); return [m, y.lastIndex]; });
show("globalZero", () => { var g = /(?:)/g; var s = "ab"; var out = []; var m; while ((m = g.exec(s)) && out.length < 6) out.push(m.index); return out; });
show("lookbehind", () => /(?<=\$)\d+/.exec("price $42")[0]);
show("negLookbehind", () => /(?<!\$)\d+/.exec("$42 7")[0]);
show("backref", () => /(a)\1/.test("aa"));
show("namedBackref", () => /(?<w>\w+)\s+\k<w>/.test("hey hey"));
show("unicodeDot", () => /^.$/u.test("😀"));
show("nonUnicodeDot", () => /^.$/.test("😀"));
show("unicodeClass", () => /\p{Letter}+/u.test("héllo"));
show("classRange", () => /[a-z]+/i.test("ABC"));
show("splitCapture", () => "a1b2c".split(/(\d)/));
show("replaceDollar", () => "abc".replace(/b/, "$$-$&-$\`-$'"));
show("replaceTagged", () => "abc".replace(/(b)/, "<$1>"));
show("matchGlobal", () => "a1a2".match(/a(\d)/g));
show("matchNamed", () => JSON.stringify("a1".match(/(?<digit>\d)/).groups));
show("matchAllInfinite", () => { var it = "ab".matchAll(/(?:)/g); var n = 0; while (!it.next().done && n < 5) n++; return n; });
show("flagsV", () => { try { return new RegExp("[a&&b]", "v").flags; } catch (e) { return e.name; } });
show("dotAll", () => /a.b/s.test("a\nb"));
show("multiline", () => /^b/m.test("a\nb"));
show("source", () => new RegExp("a/b").source);
show("escapeSlash", () => /a\/b/.source);
