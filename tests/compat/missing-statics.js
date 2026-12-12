// Recently completed statics and legacy methods:
// Proxy.revocable, JSON.rawJSON/isRawJSON, Math.f16round,
// SharedArrayBuffer.prototype.grow, RegExp.prototype.compile,
// Error.captureStackTrace, String HTML wrappers, Date legacy accessors.
console.log("html: " + "x".bold() + " " + "x".anchor('a"b') + " " + "x".link("http://e") + " " +
  "x".fontcolor("red") + " " + "x".fontsize(3) + " " + "x".big() + " " + "x".small() + " " +
  "x".sub() + " " + "x".sup() + " " + "x".fixed() + " " + "x".italics() + " " + "x".strike() + " " + "x".blink());
try { String.prototype.bold.call(null); } catch (e) { console.log("html null: " + e.name); }

const d = new Date(Date.UTC(2024, 0, 15, 10, 30, 5));
console.log("date: " + d.toUTCString() + " | " + d.toGMTString() + " same=" + (d.toUTCString === d.toGMTString) + " year=" + d.getYear());
const d2 = new Date(Date.UTC(2024, 0, 15)); d2.setYear(99);
console.log("setYear99: " + d2.getUTCFullYear());
const d3 = new Date(Date.UTC(2024, 0, 15)); d3.setYear(2025);
console.log("setYear2025: " + d3.getUTCFullYear());

console.log("f16: " + Math.f16round(0.1) + " " + (Math.f16round(65520) === Infinity) + " " + Math.f16round(-1.5) + " " + (Math.f16round(1e30) === Infinity) + " subnormal=" + (Math.f16round(5.960464477539063e-8) === 5.960464477539063e-8));

const r = /abc/gi;
const ret = r.compile("xy.z", "m");
console.log("compile: " + (ret === r) + " " + r.source + "/" + r.flags + " test=" + r.test("xyaz") + " lastIndex=" + r.lastIndex);
try { r.compile("("); } catch (e) { console.log("compile bad: " + e.name); }
console.log("compile kept: " + r.source);

console.log("raw: " + JSON.stringify(JSON.rawJSON("1")) + " " + JSON.stringify({ x: JSON.rawJSON('"s"') }) + " keys=" + JSON.stringify(Object.keys(JSON.rawJSON("1"))));
console.log("isRaw: " + JSON.isRawJSON(JSON.rawJSON("true")) + "," + JSON.isRawJSON({ rawJSON: "1" }) + "," + JSON.isRawJSON(null));
try { JSON.rawJSON("[1]"); } catch (e) { console.log("raw arr: " + e.name); }
try { JSON.rawJSON(" 1"); } catch (e) { console.log("raw ws: " + e.name); }
try { JSON.rawJSON("{bad"); } catch (e) { console.log("raw bad: " + e.name); }
console.log("raw num: " + JSON.stringify(JSON.rawJSON(1.5)));

const sab = new SharedArrayBuffer(8, { maxByteLength: 32 });
const view = new Uint8Array(sab);
view[0] = 7;
sab.grow(16);
console.log("sab: len=" + sab.byteLength + " max=" + sab.maxByteLength + " v0=" + view[0] + " vlen=" + view.length);
try { sab.grow(4); } catch (e) { console.log("sab shrink: " + e.name); }
try { sab.grow(64); } catch (e) { console.log("sab big: " + e.name); }
try { new SharedArrayBuffer(8).grow(16); } catch (e) { console.log("sab fixed: " + e.name); }

const rev = Proxy.revocable({ x: 1 }, {});
console.log("revocable: " + rev.proxy.x + " revoke=" + typeof rev.revoke + " len=" + Proxy.revocable.length + " revokeLen=" + rev.revoke.length);
rev.revoke();
rev.revoke();
try { console.log(rev.proxy.x); } catch (e) { console.log("revoked get: " + e.name); }
try { rev.proxy.x = 2; } catch (e) { console.log("revoked set: " + e.name); }
try { Proxy.revocable(1, {}); } catch (e) { console.log("revocable bad: " + e.name); }

console.log("capture: limit=" + Error.stackTraceLimit + " fn=" + typeof Error.captureStackTrace);
const tgt = { message: "m" };
Error.captureStackTrace(tgt);
console.log("captured: " + typeof tgt.stack + " first=" + tgt.stack.split("\n")[0]);
try { Error.captureStackTrace(42); } catch (e) { console.log("capture bad: " + e.name); }
