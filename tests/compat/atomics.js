const buf = new SharedArrayBuffer(16);
const a = new Int32Array(buf);
console.log(Atomics.store(a, 0, 5), Atomics.load(a, 0));
console.log(Atomics.add(a, 0, 3), Atomics.load(a, 0));
console.log(Atomics.sub(a, 0, 2), Atomics.load(a, 0));
console.log(Atomics.and(a, 0, 3), Atomics.load(a, 0));
console.log(Atomics.or(a, 0, 8), Atomics.load(a, 0));
console.log(Atomics.xor(a, 0, 1), Atomics.load(a, 0));
console.log(Atomics.exchange(a, 0, 7), Atomics.load(a, 0));
console.log(Atomics.compareExchange(a, 0, 7, 9), Atomics.load(a, 0));
console.log(Atomics.compareExchange(a, 0, 7, 1), Atomics.load(a, 0));
const u8a = new Uint8Array(new SharedArrayBuffer(2));
console.log(Atomics.store(u8a, 0, 255), Atomics.add(u8a, 0, 2), Atomics.load(u8a, 0));
const i8a = new Int8Array(new SharedArrayBuffer(2));
Atomics.store(i8a, 0, 127);
console.log(Atomics.add(i8a, 0, 1), Atomics.load(i8a, 0));
console.log(Atomics.isLockFree(1), Atomics.isLockFree(2), Atomics.isLockFree(3), Atomics.isLockFree(4), Atomics.isLockFree(8));
console.log(Atomics.notify(a, 0, 1));
console.log(Atomics.wait(a, 0, 12345, 0));
console.log(Atomics.wait(a, 0, 1, 0));
try { Atomics.load(new Float64Array(1), 0); } catch (e) { console.log(e.name); }
try { Atomics.load(a, 100); } catch (e) { console.log(e.name); }
try { Atomics.load(a, -1); } catch (e) { console.log(e.name); }
try { Atomics.load([], 0); } catch (e) { console.log(e.name); }
