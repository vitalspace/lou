// Coercion for + and Number(): boxed primitives, plain objects, functions, arrays.
var b = new Boolean(true);
var n = new Number(1);
console.log(b + true, b + 1, n + true, n + 1, b + n);
console.log({} + 1 === "[object Object]1");
console.log({valueOf: function() { return 1; }} + 1);
function f() { return 0; }
console.log(f + 1 === f.toString() + 1);
try { 1 + {valueOf: function() { return {}; }, toString: function() { return {}; }}; }
catch (e) { console.log(e instanceof TypeError); }
console.log(Number([1]), Number([1, 2]), Number(" 0x10 "), Number(" 3 "));
