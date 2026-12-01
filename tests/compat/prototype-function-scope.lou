function f() {
  var a = [];
  var o = {};
  function g() {}
  console.log(Object.getPrototypeOf(a) === Array.prototype);
  console.log(Object.getPrototypeOf(o) === Object.prototype);
  console.log(Object.getPrototypeOf(g) === Function.prototype);
  console.log(g.call(null, 1) === undefined);
}
f();
const p = { tag: 1 };
const arr = [1];
Object.setPrototypeOf(arr, p);
console.log(Object.getPrototypeOf(arr) === p, arr.tag);
const fn = function () {};
Object.setPrototypeOf(fn, p);
console.log(Object.getPrototypeOf(fn) === p, fn.tag);
var u = new Uint8Array([1, 2, 3]);
console.log(Object.getPrototypeOf(u) === Uint8Array.prototype);
