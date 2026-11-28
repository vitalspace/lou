// Symbols: local/global identity, well-known symbols, prototype methods.
var local1 = Symbol("x");
var local2 = Symbol("x");
console.log(typeof Symbol, typeof local1);
console.log(local1 === local2, local1.description);
console.log(Symbol().description);
console.log(local1.toString(), String(local1));
console.log(Symbol.iterator === Symbol.iterator, Symbol.iterator.description);
var global1 = Symbol.for("shared");
var global2 = Symbol.for("shared");
console.log(global1 === global2, Symbol.keyFor(global1), Symbol.keyFor(local1));
console.log(Symbol.for(123).description);
console.log(Symbol(1n).description, Symbol.for(2n).description);
console.log(typeof Symbol.prototype.toString, Symbol.prototype.constructor === Symbol);
console.log(Symbol.prototype.toString.call(local1));
try { new Symbol(); } catch (e) { console.log(e.name); }
try { local1 + ""; } catch (e) { console.log(e.name); }
var exotic = {};
exotic[Symbol.toPrimitive] = function (hint) { return hint + ":" + (this === exotic); };
console.log(exotic + 1);
console.log(globalThis.Symbol === Symbol);
