var s = Symbol('x');
var o = {};
o[s] = 1;
o.plain = 2;
var syms = Object.getOwnPropertySymbols(o);
console.log(syms.length, syms[0] === s, String(syms[0]));
console.log(Object.getOwnPropertyNames(o).join(','));
