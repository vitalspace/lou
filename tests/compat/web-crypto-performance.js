// Web Crypto and Performance basics.
console.log(typeof crypto, typeof performance);
console.log(typeof crypto.randomUUID, typeof crypto.getRandomValues, typeof performance.now);
const id = crypto.randomUUID();
console.log(id.length, id.split("-").length, id[14] === "4", "89ab".includes(id[19]));
const a = new Uint8Array(16);
const b = new Uint8Array(16);
console.log(crypto.getRandomValues(a) === a, crypto.getRandomValues(b) === b, a.length, b.length);
const t0 = performance.now();
const t1 = performance.now();
console.log(t0 >= 0, t1 >= t0);
try { crypto.getRandomValues(new Float64Array(2)); } catch (e) { console.log("float: " + e.name); }
try { crypto.getRandomValues([1]); } catch (e) { console.log("array: " + e.name); }
const encoded = new TextEncoder().encode("abc");
(async () => {
  const h = await crypto.subtle.digest("SHA-256", encoded);
  console.log("digest: " + new Uint8Array(h).toHex());
  try { await crypto.subtle.digest("MD5", encoded); } catch (e) { console.log("bad algorithm: " + e.name); }
})();
