// Array subclassing: builtin super() and species-aware result construction.
class MyArray extends Array {}
const m = new MyArray();
console.log("empty:", m.length, Array.isArray(m), m instanceof MyArray, m instanceof Array);
m.push(1, 2, 3);
console.log("pushed:", m.length, m.join(","), m[1]);
const mapped = m.map((x) => x * 2);
console.log("map:", mapped instanceof MyArray, mapped.join(","));
const sliced = m.slice(1);
console.log("slice:", sliced instanceof MyArray, sliced.join(","));
const reversed = m.toReversed();
console.log("toReversed:", reversed instanceof MyArray, reversed.join(","));
console.log("species:", MyArray[Symbol.species] === MyArray);
console.log("constructor:", m.constructor === MyArray);
