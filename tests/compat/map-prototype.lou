// Map methods and `size` are dispatched through Map.prototype.
const m = new Map([["a", 1], ["b", 2]]);
console.log("size: " + m.size);
console.log("accessor: " + (typeof Object.getOwnPropertyDescriptor(Map.prototype, "size").get));
const getSize = Object.getOwnPropertyDescriptor(Map.prototype, "size").get;
console.log("first-class getter: " + getSize.call(m));
console.log("own size: " + Object.hasOwn(m, "size"));
try {
  m.size();
  console.log("size() did not throw");
} catch (e) {
  console.log("size() threw: " + e.name);
}
const getMethod = Map.prototype.get;
console.log("get.call: " + getMethod.call(m, "a"));
const setMethod = Map.prototype.set;
setMethod.call(m, "c", 3);
console.log("after set: " + m.size + " has: " + m.has("c"));
console.log("delete: " + m.delete("c") + " size: " + m.size);
console.log("keys: " + [...m.keys()].join(","));
