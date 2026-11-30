// ES2025 Set composition methods and small static builtins.
console.log(Array.of(1, 2, 3));
console.log(Array.of().length);
console.log(String.raw({ raw: ["a", "b", "c"] }, 1, 2));
console.log(String.raw({ raw: ["x"] }));

const a = new Set([1, 2, 3]);
const b = new Set([3, 4]);
console.log([...a.union(b)]);
console.log([...a.intersection(b)]);
console.log([...a.difference(b)]);
console.log([...a.symmetricDifference(b)]);
console.log(a.isSubsetOf(new Set([1, 2, 3, 4])));
console.log(a.isSupersetOf(new Set([1, 2])));
console.log(a.isDisjointFrom(new Set([9, 10])));

const setLike = {
  size: 2,
  has(value) { return value === 2 || value === 7; },
  keys() { return new Set([2, 7]).keys(); },
};
console.log([...new Set([1, 2]).intersection(setLike)]);
console.log([...new Set([1]).union(setLike)]);

const nanSet = new Set([NaN, NaN]);
console.log(nanSet.size);
const key = {};
const objectSet = new Set([key, key]);
console.log(objectSet.size);

var P = Promise;
P.try(() => 42).then(value => console.log(value));
P.try(() => { throw new Error("boom"); }).catch(error => console.log(error.message));