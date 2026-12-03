function show(label, value) {
  const keys = Object.keys(value);
  console.log(label, keys.join("|"), keys.map(k => Array.isArray(value[k]) ? value[k].join(",") : String(value[k])).join(";"));
}
show("ints", Object.groupBy([1, 2, 3, 4], x => x % 2));
show("undef", Object.groupBy([1, 2], x => undefined));
show("null", Object.groupBy([1, 2], x => null));
const sym = Symbol("s");
const grouped = Object.groupBy([1], x => sym);
console.log("symbol", Object.getOwnPropertySymbols(grouped).length, grouped[sym].length);
const mg = Map.groupBy([1, 2, 3], x => x % 2);
console.log("map", mg.get(0).join(","), mg.get(1).join(","), mg.size);
