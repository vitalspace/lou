// lastIndex storage and coercion, exec indices in code units, and
// @@replace resetting lastIndex for global regexps.
function t(label, fn) {
  try { console.log(label, fn()); } catch (e) { console.log(label, e.name); }
}
var r = /a/g;
r.lastIndex = -1;
console.log("neg", r.lastIndex, r.exec("aa").index, r.lastIndex);
r.lastIndex = "1";
console.log("str", r.exec("aa").index, r.lastIndex);
r.lastIndex = 1.7;
console.log("float", r.exec("aa").index, r.lastIndex);
t("desc", () => JSON.stringify(Object.getOwnPropertyDescriptor(/./, "lastIndex")));
t("ownnames", () => Object.getOwnPropertyNames(/a/).join(","));
t("hasown", () => Object.prototype.hasOwnProperty.call(/a/, "lastIndex"));
t("inop", () => ["source" in /a/, "lastIndex" in /a/, "exec" in /a/, "foo" in /a/].join(","));
t("method-hasown", () => /a/.hasOwnProperty("lastIndex"));
var g = /a/g;
g.lastIndex = 5;
console.log("replace-reset", "aa".replace(g, "b"), g.lastIndex);
t("replace-dollar-lt", () => "abc".replace(/b/, "$<x>"));
t("replace-named", () => "2026-02".replace(/(?<y>\d+)-(?<m>\d+)/u, "$<m>/$<y>"));
t("unicode-index", () => "𝐁".match(/./du).indices[0].join(","));
t("search-index", () => "𝐁a".search(/a/u));
