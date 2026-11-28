// Every non-arrow function gets its own arguments object.
function f(a, b) {
  console.log(typeof arguments, arguments.length, arguments[0], arguments[1]);
}
f(7, 8);
var o = { m: function (x) { console.log(arguments.length, arguments[1]); } };
o.m(1, 2);
function h(arguments) { return arguments; }
console.log(h(4));
function nested() { return function () { return arguments[0]; }; }
console.log(nested()(5));
