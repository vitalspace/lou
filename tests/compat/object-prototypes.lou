// Prototype identity and user-constructor instances
function Foo() { this.x = 1; }
function Bar() {}
const f = new Foo();
console.log(f instanceof Foo, f instanceof Object);
console.log(Object.getPrototypeOf(f) === Foo.prototype);
console.log(Foo.prototype.constructor === Foo);
console.log(Object.getPrototypeOf(Foo) === Object.getPrototypeOf(Bar));
console.log(Object.getPrototypeOf([]) === Array.prototype);
console.log(Object.getPrototypeOf({}) === Object.prototype);
console.log(Array.prototype.constructor === Array);
console.log(Object.prototype.constructor === Object);

// A constructor prototype can be replaced
const originalProto = Foo.prototype;
Foo.prototype = { marker: 1 };
const replaced = new Foo();
console.log(Foo.prototype === originalProto, Foo.prototype.marker);
console.log(replaced instanceof Foo);
console.log(Object.getPrototypeOf(replaced) === Foo.prototype);

// Object.create builds a real prototype chain
const base = { greet: function () { return "hi"; } };
const derived = Object.create(base);
derived.name = "child";
console.log(derived.greet(), derived.name);
console.log(Object.getPrototypeOf(derived) === base);
console.log(derived instanceof Object);

// Property descriptors: flags, accessors and freeze
const o = {};
Object.defineProperty(o, "hidden", { value: 42, writable: false, enumerable: false, configurable: false });
console.log(o.hidden, Object.keys(o).length);
o.hidden = 7;
console.log(o.hidden);
let backing = 10;
Object.defineProperty(o, "half", {
  get: function () { return backing / 2; },
  set: function (v) { backing = v; },
  enumerable: true,
  configurable: true
});
console.log(o.half);
o.half = 20;
console.log(o.half);
Object.defineProperties(o, {
  a: { value: 1, enumerable: true },
  b: { value: 2, enumerable: true }
});
console.log(o.a, o.b, Object.keys(o).length);
const frozen = Object.freeze({ k: 1 });
frozen.k = 2;
console.log(frozen.k, Object.isFrozen(frozen));
try { Object.defineProperty(frozen, "k", { value: 3 }); } catch (e) { console.log(e.name); }

// Builtin prototype methods are first-class and honour .call
const mapper = Array.prototype.map;
console.log(mapper.call([1, 2, 3], function (n) { return n * 2; }).join(","));
console.log(Array.prototype.slice.call([1, 2, 3], 1).join(","));
console.log(typeof Array.prototype.map);
