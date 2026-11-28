// Builtin constructors expose a stable, method-bearing prototype.
console.log(typeof String.prototype, typeof String.prototype.toUpperCase);
console.log(String.prototype.constructor === String);
console.log(typeof Number.prototype.toFixed, Number.prototype.constructor === Number);
console.log(typeof Date.prototype.getTime, Date.prototype.constructor === Date);
console.log(typeof Map.prototype.get, Map.prototype.constructor === Map);
console.log(String.prototype.toUpperCase.call("abc"));
console.log(String.prototype.slice.call("abcdef", 1, 3));
console.log(Array.prototype.map.call([1, 2, 3], function (x) { return x * 2; }).join(","));
console.log(Object.getPrototypeOf(String.prototype) === Object.prototype);
console.log(typeof Uint8Array.prototype);
