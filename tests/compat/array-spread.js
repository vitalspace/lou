const iter = {
  [Symbol.iterator]() {
    let i = 0;
    return { next() { return i < 3 ? { value: i++, done: false } : { done: true }; } };
  }
};
console.log([...iter].join(","));
const holes = [...[1, , 3]];
console.log(holes.length, holes[1] === undefined);
const sym = Symbol("s");
const source = { a: 1, [sym]: 2 };
const copy = { ...source, b: 3 };
console.log(copy.a, copy.b, copy[sym], Object.keys(copy).length);
console.log(Object.prototype.hasOwnProperty.call(copy, sym));
console.log(String([1, 2, , 4, 5]));
console.log([1, 2, , 4, 5] + "");
console.log(`${[1, 2, , 4, 5]}`);