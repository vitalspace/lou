console.log('abc'[0], 'abc'[3], 'abc'[1.5]);
console.log((42)[0], true[0]);
console.log(/a/.source, /a/[Symbol.match] !== undefined);
const it = 'a1b2'.matchAll(/([a-z])(\d)/g);
const arr = [...it];
console.log(arr.length, arr[0][0], arr[0][1], arr[0][2]);
