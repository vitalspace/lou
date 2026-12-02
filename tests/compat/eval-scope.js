var x = "outer";

function direct() {
  var x = "inner";
  return eval("x");
}
console.log(direct());

// Indirect eval runs in global scope and cannot see the caller's bindings.
function indirect() {
  var local = "inner";
  var e = eval;
  return e("typeof local");
}
console.log(indirect());

function varInEval() {
  eval("var made = 7;");
  return made;
}
console.log(varInEval());

// A strict eval gets its own variable environment.
function strictEval() {
  eval("'use strict'; var isolated = 1;");
  return typeof isolated;
}
console.log(strictEval());

try { eval("let ="); } catch (e) { console.log(e.name); }
try { eval("throw new TypeError('boom')"); } catch (e) { console.log(e.name, e.message); }

var f = eval("(function () { return 42; })");
console.log(f());

// Direct eval shares the lexical scope of the caller.
function lexical() {
  let captured = 5;
  return eval("captured + 1");
}
console.log(lexical());
