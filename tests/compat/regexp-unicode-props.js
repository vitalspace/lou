// Unicode property escapes: scripts, categories, Emoji, invalid
// names, and flag-dependent escape parsing.
function t(label, fn) {
  try { console.log(label, fn()); } catch (e) { console.log(label, e.name); }
}
t("greek", () => /\p{Script=Greek}+/u.test("αβγ"));
t("grek-code", () => /\p{Script=Grek}/u.test("α"));
t("han", () => /\p{Script=Han}/u.test("漢"));
t("hani-code", () => /\p{Script=Hani}/u.test("漢"));
t("unknown", () => /\p{Script=Unknown}/u.test("\u0378"));
t("inherited", () => /\p{Script=Inherited}/u.test("\u0300"));
t("emoji", () => /\p{Emoji}/u.test("😀"));
t("emoji-pres", () => /\p{Emoji_Presentation}/u.test("😀"));
t("bad-name", () => new RegExp("\\p{Foo}", "u"));
t("bad-script", () => new RegExp("\\p{Script=Nope}", "u"));
t("caret-neg", () => new RegExp("\\p{^L}", "u"));
t("binary-value", () => new RegExp("\\p{Emoji=yes}", "u"));
t("no-u-p", () => /\p{L}/.test("p{L}"));
t("u-brace-big", () => new RegExp("\\u{110000}", "u"));
t("u-bad-hex", () => new RegExp("\\uZZ", "u"));
t("u-leading-zeros", () => /\u{000000003f}/u.test("?"));
t("dup-named-alt", () => /(?<x>a)|(?<x>b)/.exec("b").groups.x);
t("dup-named-same", () => new RegExp("(?<x>a)(?<x>b)"));
t("fwd-backref", () => /\1(a)/.test("a"));
t("fwd-named-backref", () => /\k<x>(?<x>a)/.test("a"));
t("surrogate-pair-class", () => /^[\ud834\udf06]$/u.test("\ud834\udf06"));
t("lf-in-regex", () => eval('"/\\n/"'));
t("esc-lf-in-regex", () => eval('"/\\\\\\n/"'));
t("string-lengths", () => ["héllo".length, "😀".length, [..."😀"].length].join(","));
