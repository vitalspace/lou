// Restricted productions: no LineTerminator in yield/arrow positions,
// invalid update targets, and postfix/prefix ++ across lines.
function* gen() {
  yield
  42;
  yield 7;
}
console.log(gen().next().value);
function* gen2() {
  var v = yield 1;
  yield v;
}
var it = gen2();
console.log(it.next().value, it.next(99).value);
var a = 1;
var b = 2;
a
++b;
console.log(a, b);
function t(code) {
  try { eval(code); console.log("no throw"); } catch (e) { console.log(e.name); }
}
t("++5;");
t("var f = () => 1; ++f;");
t("const g = ()\n=> 3;");
