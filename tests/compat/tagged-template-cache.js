function tag(t) { return t; }
function f() { return tag`a${1}b`; }
const a = f(), b = f();
console.log(a === b, a.raw === b.raw);
console.log(Object.isFrozen(a), Object.isFrozen(a.raw), a[0], a.raw[0], a.length);
console.log(Object.keys(a).join(','), Object.keys(a.raw).join(','));
console.log(Object.getOwnPropertyDescriptor(a, 0).writable, Object.getOwnPropertyDescriptor(a, 'raw').enumerable);
console.log(Object.getOwnPropertyDescriptor(a, 'length').enumerable);
a[0] = 'x';
console.log(a[0]);
