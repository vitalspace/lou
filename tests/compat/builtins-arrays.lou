// Array builtins: holes, thisArg, generic array-likes, copy vs mutate.
const sparse = [1, , 3];
const doubled = sparse.map((x) => x * 2);
console.log("map holes:", doubled.join(","), doubled.length, 1 in doubled);
let seen = "";
sparse.forEach((x) => { seen += x; });
console.log("forEach skips holes:", seen);
console.log("filter holes:", sparse.filter(() => true).length);
console.log("indexOf hole:", sparse.indexOf(undefined), "includes hole:", sparse.includes(undefined));

const ctx = { factor: 10 };
console.log("map thisArg:", [1, 2, 3].map(function (x) { return x * this.factor; }, ctx).join(","));
console.log("filter thisArg:", [1, 2, 3].filter(function (x) { return x > this.factor / 10; }, ctx).join(","));
console.log("some thisArg:", [1, 2, 3].some(function (x) { return x === this.factor / 5; }, ctx));
console.log("every thisArg:", [1, 2, 3].every(function (x) { return x <= this.factor; }, ctx));
console.log("find thisArg:", [1, 2, 3].find(function (x) { return x === this.factor / 5; }, ctx));

const arrayLike = { 0: "a", 1: "b", length: 2 };
console.log("generic map:", Array.prototype.map.call(arrayLike, (x) => x.toUpperCase()).join(","));
console.log("generic slice:", Array.prototype.slice.call(arrayLike, 1).join(","));
console.log("generic reduce:", Array.prototype.reduce.call(arrayLike, (a, b) => a + b, ""));
console.log("generic string map:", Array.prototype.map.call("ab", (c) => c + "!").join(","));

const base = [3, 1, 2];
console.log("toReversed:", base.join(","), "|", base.toReversed().join(","));
console.log("toSorted:", base.join(","), "|", base.toSorted().join(","));
console.log("with:", base.join(","), "|", base.with(1, 9).join(","));
console.log("toSpliced:", base.join(","), "|", base.toSpliced(1, 1, "x").join(","));
const copied = base.slice();
copied.reverse();
console.log("slice is a copy:", base.join(","), "|", copied.join(","));
base.sort();
console.log("sort mutates:", base.join(","));
console.log("at:", [10, 20, 30].at(-1), [10, 20, 30].at(0));
console.log("flat:", [1, [2, [3]]].flat(2).join(","), [1, 2].flatMap((x) => [x, x]).join(","));
console.log("Array.of:", Array.of(1, 2, 3).join(","));
console.log("Array.from:", Array.from("abc").join(","), Array.from([1, , 3]).length);
console.log("isArray:", Array.isArray([]), Array.isArray({}));
console.log("species:", Array[Symbol.species] === Array, typeof Array[Symbol.species]);
try {
  [].reduce((a, b) => a + b);
  console.log("reduce empty did not throw");
} catch (e) {
  console.log("reduce empty threw:", e.name);
}
