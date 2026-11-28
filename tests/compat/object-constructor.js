var o = {};
console.log(Object(o) === o, Object(null) !== null);
var boxed = Object(2n);
console.log(typeof boxed, boxed.valueOf() === 2n);
console.log(Object(3).valueOf());
