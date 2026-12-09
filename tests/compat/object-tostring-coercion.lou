// ToPrimitive / ToString coercion through user-defined toString,
// valueOf and @@toPrimitive, including String() and array join.

const plain = { toString() { return "custom"; } };
console.log(String(plain));
console.log(plain + "");
console.log(`${plain}`);

class C {
  toString() { return "classy"; }
}
console.log(String(new C()));

const order = [];
const both = {
  valueOf() { order.push("valueOf"); return {}; },
  toString() { order.push("toString"); return "from-toString"; },
};
console.log(String(both), order.join(","));
order.length = 0;
console.log(both + "", order.join(","));

const exotic = {
  [Symbol.toPrimitive](hint) { return hint === "string" ? "prim-string" : "prim-other"; },
};
console.log(String(exotic));
console.log(exotic + "");

const bad = {
  valueOf() { return {}; },
  toString() { return {}; },
};
let threw = "";
try { String(bad); } catch (e) { threw = e.name; }
console.log("bad throws:", threw);

const num = { valueOf() { return 42; } };
console.log(String(num), num + 1);

// Array join and String(array) go through ToString per element.
console.log([plain, 1].join(","));
console.log(String([plain, 2]));
console.log([plain] + "");

// Limited toString returning a non-string falls through to valueOf.
const fallthrough = {
  toString() { return {}; },
  valueOf() { return "value-result"; },
};
console.log(String(fallthrough));

// Functions stringify to their source.
function sampleFn(a) { return a + 1; }
console.log(String(sampleFn) === sampleFn.toString());
console.log(typeof String(sampleFn));
