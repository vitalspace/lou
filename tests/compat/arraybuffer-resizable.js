const b = new ArrayBuffer(4, { maxByteLength: 8 });
console.log("init", b.resizable, b.maxByteLength, b.byteLength);
const ta = new Uint8Array(b);
const fixed = new Uint8Array(b, 0, 2);
const dv = new DataView(b);
console.log("views", ta.length, fixed.length, dv.byteLength);
b.resize(8);
console.log("grow", ta.length, fixed.length, dv.byteLength, b.byteLength);
b.resize(2);
console.log("shrink", ta.length, fixed.length, dv.byteLength, b.byteLength);
try { b.resize(10); } catch (e) { console.log("too big", e.name); }
const t = b.transfer();
console.log("transfer", t.resizable, t.maxByteLength, t.byteLength, b.detached);
const b2 = new ArrayBuffer(4, { maxByteLength: 8 });
const t2 = b2.transferToFixedLength();
console.log("transferFixed", t2.resizable, t2.maxByteLength, t2.byteLength);
const b3 = new ArrayBuffer(4, { maxByteLength: 8 });
const t3 = b3.transfer(2);
console.log("transfer2", t3.resizable, t3.maxByteLength, t3.byteLength);
try { new ArrayBuffer(4, { maxByteLength: 2 }); } catch (e) { console.log("max<len", e.name); }
const b4 = new ArrayBuffer(4, { maxByteLength: 4 });
console.log("equal", b4.resizable, b4.maxByteLength);
const b5 = new ArrayBuffer(4, { maxByteLength: 8 });
b5.resize(8); b5.resize(3);
console.log("resize back", b5.byteLength, new Uint8Array(b5).length);
const b6 = new ArrayBuffer(4, { maxByteLength: 8 });
const fixed6 = new Uint8Array(b6, 0, 4);
b6.resize(2);
console.log("oob fixed", fixed6.length, fixed6.byteLength, fixed6[0]);
