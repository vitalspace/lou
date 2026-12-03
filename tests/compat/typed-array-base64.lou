const u = new Uint8Array([0, 1, 2, 251, 252, 253, 254, 255]);
console.log("b64", u.toBase64());
console.log("url", u.toBase64({ alphabet: "base64url" }));
console.log("nopad", u.toBase64({ omitPadding: true }));
console.log("url nopad", u.toBase64({ alphabet: "base64url", omitPadding: true }));
console.log("empty", JSON.stringify(new Uint8Array(0).toBase64()));
for (const s of ["AAEC", "AAE", "AAE=", "AAE==", "A A E C", "AAEC\n", "____", "++//", "-_", "A", "AA", "AAA", "AAAA", "AA=A", "AA$C"]) {
  for (const opts of [undefined, { alphabet: "base64url" }, { lastChunkHandling: "strict" }, { lastChunkHandling: "stop-before-partial" }]) {
    try { console.log("from", JSON.stringify(s), JSON.stringify(opts), Array.from(Uint8Array.fromBase64(s, opts))); }
    catch (e) { console.log("from", JSON.stringify(s), JSON.stringify(opts), e.name); }
  }
}
const dst = new Uint8Array(3);
for (const s of ["AAEC", "AAECAwQ", "AAE", "A", "A A E C", "AA E", "AAE="]) {
  try { const r = dst.fill(9).setFromBase64(s); console.log("set", JSON.stringify(s), JSON.stringify(r), Array.from(dst)); }
  catch (e) { console.log("set", JSON.stringify(s), e.name, Array.from(dst)); }
}
for (const opts of [{ alphabet: "bad" }, { lastChunkHandling: "bad" }, { alphabet: 5 }, { omitPadding: 1 }]) {
  try { console.log(JSON.stringify(opts), new Uint8Array([1, 2, 3]).toBase64(opts)); } catch (e) { console.log(JSON.stringify(opts), e.name); }
  try { console.log("from", JSON.stringify(opts), Array.from(Uint8Array.fromBase64("AAAA", opts))); } catch (e) { console.log("from", JSON.stringify(opts), e.name); }
}
