console.log(typeof Uint8Array.prototype.slice, typeof Uint8Array.prototype.map);
var a = new Uint8Array([1, 2, 3]);
console.log(a.slice(1).join(','), a.map(function (x) { return x * 2; }).join(','));
