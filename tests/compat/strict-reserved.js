// Strict-mode reserved words and `let` as an identifier.
function t(code) {
  try { console.log(eval(code)); } catch (e) { console.log(e.name); }
}
t("var public = 1; public");
t("\"use strict\"; var public = 1;");
t("\"use strict\"; var static = 1;");
t("\"use strict\"; var yield = 1;");
t("\"use strict\"; (function (public) {});");
t("\"use strict\"; public = 1;");
t("\"use strict\"; public;");
t("\"use strict\"; typeof public;");
t("var let = 7; let");
t("let = 5; let");
t("(function (let) { return let; })(9)");
t("var let2 = {x: 1}; let2.x");
// Line continuations and escapes do not make a directive.
function notStrict1() {
  'use str\
ict';
  return this === globalThis;
}
console.log(notStrict1());
function notStrict2() {
  'use\u0020strict';
  return this === globalThis;
}
console.log(notStrict2());
function notStrict3() {
  `use strict`;
  return this === globalThis;
}
console.log(notStrict3());
