// Instances are linked into the real prototype chain of their constructor.
const checks = [
  ["array", Object.getPrototypeOf([]) === Array.prototype],
  ["set", Object.getPrototypeOf(new Set()) === Set.prototype],
  ["map", Object.getPrototypeOf(new Map()) === Map.prototype],
  ["uint8array", Object.getPrototypeOf(new Uint8Array()) === Uint8Array.prototype],
  ["date", Object.getPrototypeOf(new Date()) === Date.prototype],
  ["regexp", Object.getPrototypeOf(/a/) === RegExp.prototype],
  ["error", Object.getPrototypeOf(new Error()) === Error.prototype],
  ["typeerror", Object.getPrototypeOf(new TypeError()) === TypeError.prototype],
  ["promise", Object.getPrototypeOf(Promise.resolve()) === Promise.prototype],
  ["null-proto", Object.getPrototypeOf(Object.create(null)) === null],
  ["error-chain", Object.getPrototypeOf(TypeError.prototype) === Error.prototype],
  ["weakmap", Object.getPrototypeOf(new WeakMap()) === WeakMap.prototype],
  ["weakset", Object.getPrototypeOf(new WeakSet()) === WeakSet.prototype],
  ["boolean-wrapper", Object.getPrototypeOf(new Boolean(true)) === Boolean.prototype],
  ["number-wrapper", Object.getPrototypeOf(new Number(1)) === Number.prototype],
  ["string-wrapper", Object.getPrototypeOf(new String("x")) === String.prototype],
  ["string-primitive", Object.getPrototypeOf("") === String.prototype],
  ["number-primitive", Object.getPrototypeOf(1) === Number.prototype],
  ["boolean-primitive", Object.getPrototypeOf(true) === Boolean.prototype],
  ["symbol-primitive", Object.getPrototypeOf(Symbol("s")) === Symbol.prototype],
  ["proxy", Object.getPrototypeOf(new Proxy({}, {})) === Object.prototype],
  ["proxy-array", Object.getPrototypeOf(new Proxy([], {})) === Array.prototype],
];
for (let i = 0; i < checks.length; i++) console.log(checks[i][0] + ": " + checks[i][1]);

console.log("typeof Set.prototype.add: " + typeof Set.prototype.add);
console.log("typeof Map.prototype.get: " + typeof Map.prototype.get);
console.log("typeof Uint8Array.prototype.slice: " + typeof Uint8Array.prototype.slice);

const s = new Set();
const add = Set.prototype.add;
add.call(s, 1);
add.call(s, 2);
console.log("add.call size: " + s.size);

const arr = [];
Object.setPrototypeOf(arr, null);
console.log("array without prototype length: " + arr.length);
console.log("string wrapper methods: " + new String("abc").toUpperCase() + " " + new String("abc").length);
console.log("number wrapper valueOf: " + new Number(2).valueOf());
console.log("primitive constructors: " + ("".constructor === String) + " " + ((1).constructor === Number) + " " + (true.constructor === Boolean));
console.log("number method property: " + typeof (1).toFixed);

try {
  const fn = function () {};
  Object.setPrototypeOf(fn, null);
  console.log("fn.call after null prototype: " + typeof fn.call);
  fn.call(null);
  console.log("fn.call did not throw");
} catch (e) {
  console.log("fn.call threw: " + e.name);
}
