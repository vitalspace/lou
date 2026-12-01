const a = new Uint8Array([1, 2, 3, 2]);
const seen = [];
console.log(a.findLast(function (v, i) { seen.push(i); return v === 2; }), seen.join(','));
console.log(a.findLastIndex(function (v) { return v === 2; }));
console.log(a.findLast(function (v) { return v === 99; }), a.findLastIndex(function (v) { return v === 99; }));
console.log(a.lastIndexOf(2), a.lastIndexOf(2, -2), a.lastIndexOf(2, 100), a.lastIndexOf(2, -100));
console.log(a.lastIndexOf(2, undefined), a.lastIndexOf(NaN));
const reversed = a.toReversed();
const sorted = a.toSorted(function (x, y) { return y - x; });
const replaced = a.with(-1, 7);
console.log(reversed.join(','), sorted.join(','), replaced.join(','));
console.log(a.join(','));
try { a.with(9, 7); } catch (e) { console.log(e.name); }
try { a.with(-9, 7); } catch (e) { console.log(e.name); }
console.log(a.toLocaleString(), new BigInt64Array([1n, 2n]).toLocaleString());
const b = new Int16Array([3, 1, 2]);
console.log(b.toSorted().join(','), b.join(','));
