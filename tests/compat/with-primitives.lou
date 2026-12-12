// with: ToObject on primitives, prototype-chain bindings, delete,
// var initializers, and abrupt-completion propagation.
function show(label, fn) {
  try { console.log(label, fn()); } catch (e) { console.log(label, e.name); }
}
show("null", () => { with (null) {} });
show("undef", () => { with (undefined) {} });
with ("abc") { console.log("strlen", length); }
with (42) { console.log("numtype", typeof x); }
var base = {a: 1};
var child = Object.create(base);
child.b = 2;
with (child) { console.log("proto", a, b); a = 99; }
console.log("proto-after", base.a, child.a);
var o2 = {x: 42};
with (o2) { var x = "set in with"; }
console.log("var-with", o2.x, x);
var o3 = {p: 1};
with (o3) { console.log("del", delete p, o3.p); }
var n = 0;
while (true) { with ({}) { n++; break; } }
console.log("break-with", n);
function retWith() { with ({v: 9}) { return v; } }
console.log("return-with", retWith());
try { with ({}) { throw new Error("boom"); } } catch (e) { console.log("throw-with", e.message); }
var unsc = {y: 1};
unsc[Symbol.unscopables] = {y: 0};
var y = "outer-y";
with (unsc) { console.log("unscopables-falsey", y); }
