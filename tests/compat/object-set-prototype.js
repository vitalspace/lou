var p = { inherited: 7 };
var arr = [1, 2];
console.log(Object.setPrototypeOf(arr, p) === arr, arr.inherited, Object.getPrototypeOf(arr) === p, arr.length);
function fn() { return 1; }
Object.setPrototypeOf(fn, p);
console.log(fn.inherited, Object.getPrototypeOf(fn) === p, fn());
var o = {};
Object.setPrototypeOf(o, null);
console.log(Object.getPrototypeOf(o));
try { Object.setPrototypeOf(o, 1); } catch (e) { console.log(e.name); }
