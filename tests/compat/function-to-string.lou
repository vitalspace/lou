// Function.prototype.toString returns the original source for user functions.
function f(a, b) { return a + b; }
const g = (x) => x + 1;
const h = x => x * 2;
const obj = { m(v) { return v; }, get k() { return 1; } };
console.log(f.toString());
console.log(g.toString());
console.log(h.toString());
console.log(obj.m.toString());
console.log(Object.getOwnPropertyDescriptor(obj, "k").get.toString());
console.log(f.toString() === f.toString());
console.log((() => ({ a: 1 })).toString());
class C { method() { return 2; } }
console.log(C.toString());
console.log(C.prototype.method.toString());
console.log(C.toString === Function.prototype.toString);
console.log(Array.prototype.map.toString === Function.prototype.toString);
const generated = new Function("a", "return a + 1");
console.log(generated.toString());
console.log(new Function("return 2").toString());
