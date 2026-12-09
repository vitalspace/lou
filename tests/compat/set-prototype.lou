// Set methods and `size` are dispatched through Set.prototype.
const s = new Set([1, 2, 3]);
console.log("size: " + s.size);
console.log("accessor: " + (typeof Object.getOwnPropertyDescriptor(Set.prototype, "size").get));
const getSize = Object.getOwnPropertyDescriptor(Set.prototype, "size").get;
console.log("first-class getter: " + getSize.call(s));
console.log("own size: " + Object.hasOwn(s, "size"));
try {
  s.size();
  console.log("size() did not throw");
} catch (e) {
  console.log("size() threw: " + e.name);
}
const add = Set.prototype.add;
add.call(s, 4);
console.log("after add: " + s.size + " has: " + s.has(4));
console.log("delete: " + s.delete(4) + " size: " + s.size);
const values = Set.prototype.values;
const it = values.call(s);
console.log("iterator next: " + it.next().value);
console.log("union: " + [...s.union(new Set([3, 9]))].join(","));
