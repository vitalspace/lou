// Indirect eval, globalThis.eval, non-string eval, completion values,
// and break/continue legality inside eval code.
console.log(eval(42), eval(null), eval(true));
console.log(eval("1; var qq = 2;"), eval("var qq = 2;"));
delete globalThis.qq;
console.log(globalThis.eval("var gv = 6;"), globalThis.gv, gv);
delete globalThis.gv;
var e = eval;
e("var iv = 5;");
console.log(globalThis.iv, delete globalThis.iv, typeof iv);
function captured() {
  let c = 100;
  var fn = eval("(function(){ return c; })");
  return fn();
}
console.log(captured());
function viaVar() {
  let c = 101;
  eval("var fn2 = function(){ return c; };");
  return fn2();
}
console.log(viaVar());
var obj2 = {a: 41};
with (obj2) { console.log(eval("a + 1")); }
try { eval("break outer;"); } catch (err) { console.log(err.name); }
try { eval("continue;"); } catch (err) { console.log(err.name); }
console.log(eval("for (var i = 0; i < 3; i++) { if (i === 1) continue; } i"));
console.log(eval("'use strict'; var sv = 1; typeof sv"), typeof sv);
