console.log(typeof Iterator, typeof Iterator.from);
const it = [1, 2, 3].values();
console.log(it.next().value);
console.log(JSON.stringify(it.map(x => x * 2).toArray()));
console.log(JSON.stringify([1, 2, 3, 4].values().filter(x => x % 2 === 0).toArray()));
console.log(JSON.stringify([1, 2, 3].values().take(2).toArray()));
console.log(JSON.stringify([1, 2, 3].values().drop(1).toArray()));
console.log(JSON.stringify([[1, 2], [3]].values().flatMap(x => x).toArray()));
console.log([1, 2, 3].values().reduce((a, b) => a + b, 0));
console.log([1, 2, 3].values().some(x => x === 2), [1, 2, 3].values().every(x => x > 0));
console.log([1, 2, 3].values().find(x => x > 1));
let seen = '';
[1, 2].values().forEach((v, i) => { seen += i + ':' + v + ','; });
console.log(seen);
function* gen() { yield 1; yield 2; yield 3; }
console.log(JSON.stringify(gen().map(x => x + 10).take(2).toArray()));
console.log(JSON.stringify(Iterator.from('ab').toArray()));
console.log(JSON.stringify(Iterator.from([7, 8]).map(x => x + 1).toArray()));
const plain = { next: function () { return { done: true }; } };
console.log(Iterator.from(plain) === plain);
const detached = [1].values().map;
try { detached(x => x); } catch (e) { console.log(e.name); }
