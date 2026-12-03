const s = new SharedArrayBuffer(8);
new Uint8Array(s).set([1,2,3,4,5,6,7,8]);
console.log(typeof s.slice, s.slice(2, 5).byteLength, Array.from(new Uint8Array(s.slice(2, 5))).join(','));
