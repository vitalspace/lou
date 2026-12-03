function show(label, fn) { try { console.log(label, JSON.stringify(fn())); } catch (e) { console.log(label, e.name); } }
const b = new ArrayBuffer(4);
new Uint8Array(b).set([1, 2, 3, 4]);
const view = new Uint8Array(b);
const cloned = structuredClone(view, { transfer: [b] });
console.log("cloned", Array.from(cloned), "old", b.byteLength, b.detached, view.length);
show("clone-detached", () => structuredClone(b).byteLength);
show("transfer-again", () => structuredClone(new ArrayBuffer(1), { transfer: [b] }));
const dup = new ArrayBuffer(1);
show("dup", () => structuredClone(new ArrayBuffer(1), { transfer: [dup, dup] }));
const s = new SharedArrayBuffer(4);
show("transfer-shared", () => structuredClone(1, { transfer: [s] }));
show("non-buffer", () => structuredClone(1, { transfer: [1] }));
const c = new ArrayBuffer(2);
const r = structuredClone({ a: c, b: c }, { transfer: [c] });
console.log("shared-ref", r.a === r.b, c.detached);
