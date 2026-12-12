// Object.prototype legacy helpers: isPrototypeOf, __defineGetter__/__defineSetter__,
// __lookupGetter__/__lookupSetter__, __proto__, toLocaleString delegation,
// Array.prototype.toLocaleString and @@isConcatSpreadable in concat.
const base = { greet() { return "hi"; } };
const child = Object.create(base);
console.log("isPrototypeOf: " + Object.prototype.isPrototypeOf.call(base, child) + "," +
  Object.prototype.isPrototypeOf.call(base, {}) + "," + base.isPrototypeOf(child) + "," +
  Object.prototype.isPrototypeOf.call(Array.prototype, []));
try { Object.prototype.isPrototypeOf.call(null, {}); } catch (e) { console.log("isProto null: " + e.name); }
try { Object.prototype.isPrototypeOf.call(undefined, {}); } catch (e) { console.log("isProto undef: " + e.name); }

const o = {};
o.__defineGetter__("x", function() { return 42; });
o.__defineSetter__("x", function(v) { this._x = v; });
console.log("accessor: " + o.x + " getterFn=" + (typeof o.__lookupGetter__("x")) + " setterFn=" + (typeof o.__lookupSetter__("x")) + " missing=" + o.__lookupGetter__("nope"));
o.x = 7;
console.log("setter wrote: " + o._x);
const xdesc = Object.getOwnPropertyDescriptor(o, "x");
console.log("accessor keys: " + JSON.stringify(Object.keys(o)) + " desc enum=" + xdesc.enumerable + " conf=" + xdesc.configurable + " hasGet=" + (typeof xdesc.get));
try { o.__defineGetter__("y", 42); } catch (e) { console.log("defineGetter bad: " + e.name); }

const plain = { toString() { return "custom"; } };
console.log("toLocaleString delegate: " + Object.prototype.toLocaleString.call(plain) + " / " + plain.toLocaleString());
console.log("toLocaleString plain: " + ({}).toLocaleString());
console.log("proto get: " + (({}).__proto__ === Object.prototype) + " nullproto: " + Object.getPrototypeOf(Object.prototype));
const p = {}; p.__proto__ = Array.prototype;
console.log("proto set: " + (Object.getPrototypeOf(p) === Array.prototype));
const q = {}; q.__proto__ = 42;
console.log("proto set ignore: " + (Object.getPrototypeOf(q) === Object.prototype));

console.log("array toLocaleString: " + [1, 2].toLocaleString() + " / " + [1234.5].toLocaleString("de-DE") + " / " + [[1, 2], [3]].toLocaleString());
console.log("holes: " + [null, undefined,, 1].toLocaleString());
const custom = { toLocaleString() { return "C"; } };
console.log("custom elem: " + [custom, 1].toLocaleString());
try { [1].toLocaleString("-"); } catch (e) { console.log("bad locale: " + e.name); }
try { (1).toLocaleString("-"); } catch (e) { console.log("bad locale num: " + e.name); }

const arrLike = { length: 2, 0: "a", 1: "b", [Symbol.isConcatSpreadable]: true };
const spread = [].concat(arrLike);
console.log("concat spreadable: " + spread.length + " " + spread[0] + spread[1]);
const nonSpread = [1, 2];
nonSpread[Symbol.isConcatSpreadable] = false;
const kept = [].concat(nonSpread);
console.log("concat nonspread: " + kept.length + " isArray=" + Array.isArray(kept[0]) + "," + kept[0].length);
console.log("symbol typeof: " + typeof Symbol.isConcatSpreadable);
const symArr = [1];
const hidden = Symbol("hidden");
symArr[hidden] = 42;
console.log("array symbol prop: " + symArr[hidden]);
