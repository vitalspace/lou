// RegExp ignoreCase canonicalization: Unicode simple case folding
// with /u, simple uppercase without it.
function t(label, fn) {
  try { console.log(label, fn()); } catch (e) { console.log(label, e.name); }
}
t("e-acute-u", () => /é/iu.test("É"));
t("e-acute", () => /é/i.test("É"));
t("kelvin-u", () => /k/iu.test("\u212A"));
t("kelvin", () => /k/i.test("\u212A"));
t("longs-u", () => /ſ/iu.test("S"));
t("longs", () => /ſ/i.test("S"));
t("sharp-u", () => /ß/iu.test("ẞ"));
t("sharp-cap-u", () => /ẞ/iu.test("ß"));
t("sigma-u", () => /ς/iu.test("Σ"));
t("sigma2-u", () => /[σ]/iu.test("ς"));
t("class-u", () => /[é]/iu.test("É"));
t("negclass-u", () => /[^é]/iu.test("É"));
t("negclass-u-x", () => /[^é]/iu.test("x"));
t("kelvin-class", () => /[k]/iu.test("\u212A"));
t("backref-u", () => /(é)\1/iu.test("éÉ"));
t("backref-ascii", () => /(a)\1/i.test("aA"));
t("anchor-u", () => /^héllo$/u.test("héllo"));
t("literal-emoji-u", () => /😀/u.test("😀"));
t("split-emoji-u", () => "a😀b".split(/😀/u).length);
t("word-boundary-u", () => "héllo".match(/\b\w+\b/gu)[0]);
