// structuredClone: cycles, shared references, built-in data types and errors.

const original = { a: 1, nested: { b: 2 }, arr: [1, { c: 3 }] };
original.self = original;
original.nested.parent = original;
const clone = structuredClone(original);
console.log(clone !== original, clone.self === clone, clone.nested.parent === clone);
clone.nested.b = 99;
console.log(original.nested.b, clone.nested.b);

const map = new Map([["x", { y: 1 }], ["self", null]]);
map.set("self", map);
const mapClone = structuredClone(map);
console.log(mapClone instanceof Map, mapClone.size, mapClone.get("x") !== map.get("x"), mapClone.get("self") === mapClone);

const setValue = new Set([1,2,3]);
const setClone = structuredClone(setValue);
console.log(setClone instanceof Set, setClone.size, setClone.has(2));

const date = new Date(1705312200000);
const dateClone = structuredClone(date);
console.log(dateClone instanceof Date, dateClone.getTime(), dateClone !== date);

const re = /ab+c/gi;
re.lastIndex = 2;
const reClone = structuredClone(re);
console.log(reClone instanceof RegExp, reClone.source, reClone.flags, reClone.lastIndex);

const view = new Uint8Array([7, 8, 0, 0]);
const viewClone = structuredClone(view);
console.log(viewClone instanceof Uint8Array, viewClone.join(","), viewClone.buffer !== view.buffer);

const ab = new ArrayBuffer(2);
new Uint8Array(ab)[0] = 42;
const moved = structuredClone(ab, { transfer: [ab] });
console.log(new Uint8Array(moved)[0], ab.byteLength);

try { structuredClone(() => 1); } catch (e) { console.log(e.name); }
try { structuredClone(Symbol.iterator); } catch (e) { console.log(e.name); }

const sparse = structuredClone([,]);
console.log(sparse.length, 0 in sparse);