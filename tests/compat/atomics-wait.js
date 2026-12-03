const shared = new Int32Array(new SharedArrayBuffer(8));
const plain = new Int32Array(new ArrayBuffer(8));
function t(label, fn) { try { const r = fn(); if (r && r.async !== undefined) { console.log(label, r.async, typeof r.value === "string" ? r.value : typeof r.value); } else { console.log(label, r); } } catch (e) { console.log(label, e.name); } }
t("wait-mismatch", () => Atomics.wait(shared, 0, 99, 0));
t("wait-timeout", () => Atomics.wait(shared, 0, 0, 1));
t("wait-plain", () => Atomics.wait(plain, 0, 99, 0));
t("wait-neg", () => Atomics.wait(shared, 0, 0, -1));
t("wait-bad-index", () => Atomics.wait(shared, 99, 0, 0));
t("wait-float", () => Atomics.wait(new Float32Array(new SharedArrayBuffer(8)), 0, 0, 0));
t("wait-int8", () => Atomics.wait(new Int8Array(new SharedArrayBuffer(8)), 0, 0, 0));
t("wait-big", () => Atomics.wait(new BigInt64Array(new SharedArrayBuffer(8)), 0, 0n, 0));
t("wait-bigu", () => Atomics.wait(new BigUint64Array(new SharedArrayBuffer(8)), 0, 0n, 0));
t("notify-int8", () => Atomics.notify(new Int8Array(new SharedArrayBuffer(8)), 0));
t("notify-plain", () => Atomics.notify(plain, 0));
t("wa-mismatch", () => Atomics.waitAsync(shared, 0, 99, 0));
t("wa-timeout", () => Atomics.waitAsync(shared, 0, 0, 1));
t("wa-notimeout", () => Atomics.waitAsync(shared, 0, 0));
