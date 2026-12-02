const u = new Uint8Array([0, 1, 15, 16, 255]);
console.log("toHex", u.toHex());
console.log("toHex sub", u.subarray(1, 3).toHex());
for (const s of ["00ff", "0", "0g", " 00", "", "ABCDEF", "0x00"]) {
  try { console.log("fromHex", JSON.stringify(s), Array.from(Uint8Array.fromHex(s))); }
  catch (e) { console.log("fromHex", JSON.stringify(s), e.name, e.message); }
}
const dst = new Uint8Array(3);
for (const s of ["00ff11", "00ff1122", "0", "zz", ""]) {
  try { const r = dst.fill(9).setFromHex(s); console.log("setFromHex", JSON.stringify(s), JSON.stringify(r), Array.from(dst)); }
  catch (e) { console.log("setFromHex", JSON.stringify(s), e.name, e.message, Array.from(dst)); }
}
function t(len, s) { const d = new Uint8Array(len); try { console.log(len, JSON.stringify(s), JSON.stringify(d.setFromHex(s)), Array.from(d)); } catch (e) { console.log(len, JSON.stringify(s), e.name, e.message); } }
t(0, "00"); t(1, "0"); t(1, "00zz"); t(1, "0z"); t(2, "00zz"); t(1, "0000");
console.log("proto", typeof Uint8Array.prototype.toHex, typeof Int8Array.prototype.toHex, typeof Uint8Array.fromHex);
try { Uint8Array.prototype.toHex.call(new Int8Array([1])); } catch (e) { console.log("bad receiver", e.name); }
