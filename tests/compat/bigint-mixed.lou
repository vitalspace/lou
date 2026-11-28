function attempt(fn) {
  try { return String(fn()); }
  catch (e) { return e.name + ':' + (e.constructor === TypeError); }
}
console.log(attempt(function () { return 1n - 0; }));
console.log(attempt(function () { return 1n + 1; }));
console.log(attempt(function () { return +1n; }));
console.log(String(-1n), String(1n + 2n));

console.log(0xffn, 0o777n, 0b1010n, 0xFEDCBA9876543210n);
