// Unresolved identifiers throw catchable ReferenceError, while typeof stays safe.
try {
  nope;
} catch (e) {
  console.log(e.name, e.message);
}

try {
  nope + 1;
} catch (e) {
  console.log(e.name, e.message);
}

function readMissing() {
  return missing;
}
try {
  readMissing();
} catch (e) {
  console.log(e.name, e.message);
}

console.log(typeof nope);
var declared = 1;
console.log(declared, typeof declared);
